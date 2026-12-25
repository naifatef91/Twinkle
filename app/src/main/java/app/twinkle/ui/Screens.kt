package app.twinkle.ui

import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.twinkle.Direction
import app.twinkle.R
import app.twinkle.TransferController
import app.twinkle.TransferState
import app.twinkle.data.HistoryStore
import app.twinkle.data.PickedFile
import app.twinkle.FeatureFlags
import app.twinkle.data.Settings
import app.twinkle.engine.QrPayload
import app.twinkle.engine.Snapshot
import app.twinkle.service.TransferService
import app.twinkle.ui.theme.extras
import com.journeyapps.barcodescanner.ScanContract
import com.journeyapps.barcodescanner.ScanOptions

// The home screen lives in Home.kt.

// ---------- Shared scaffold ----------
// TopBar lives in Components.kt.

@Composable
private fun Screen(content: @Composable ColumnScope.() -> Unit) {
    Column(Modifier.fillMaxSize().safeDrawingPadding(), content = content)
}

// ---------- Receive ----------

/**
 * [onHome] resets the controller and returns home; [onMinimize] returns home while a
 * transfer keeps running in the background (Home then shows the live strip).
 */
@Composable
fun ReceiveScreen(onHome: () -> Unit, onMinimize: () -> Unit = onHome) {
    val ctx = LocalContext.current
    val state by TransferController.state.collectAsStateWithLifecycle()
    // Receiving hosts a Wi-Fi Direct network, which needs Wi-Fi on. Wait for it (the notice below asks for it)
    // and start the moment it comes on, instead of failing with a connection error.
    val wifiOn = rememberWifiOn()
    LaunchedEffect(wifiOn) {
        if (wifiOn && state is TransferState.Idle) {
            TransferService.start(ctx)
            TransferController.startReceiving(ctx)
        } else if (!wifiOn && state is TransferState.Listening) {
            // The network behind the QR code went away with Wi-Fi: drop it, show the notice, start again when Wi-Fi is on.
            TransferController.reset()
        }
    }
    BackHandler { if (state is TransferState.Running) onMinimize() else onHome() }
    ConnectRequestHost()

    // Broadcast mode: scan the SENDER's code and join its network instead of hosting our own.
    var notHost by remember { mutableStateOf(false) }
    val scanSender = rememberLauncherForActivityResult(ScanContract()) { result ->
        val payload = result.contents?.let { QrPayload.decode(it) } ?: return@rememberLauncherForActivityResult
        if (payload.host) { notHost = false; TransferController.startReceivingFrom(ctx, payload) } else notHost = true
    }
    val onScanSender = {
        scanSender.launch(ScanOptions().apply { setDesiredBarcodeFormats(ScanOptions.QR_CODE); setBeepEnabled(false); setOrientationLocked(false); setPrompt(""); setCaptureActivity(ScanActivity::class.java) })
    }

    when (val s = state) {
        is TransferState.Idle -> if (!wifiOn) Screen {
            TopBar(stringResource(R.string.home_receive), onBack = onHome)
            Centered { WifiOffNotice() }
        } else Screen {
            TopBar(stringResource(R.string.home_receive), onBack = onHome)
            Centered { Spinner(stringResource(R.string.receive_preparing)) }
        }
        is TransferState.Preparing -> Screen {
            TopBar(stringResource(R.string.home_receive), onBack = onHome)
            Centered {
                Spinner(
                    when ((s as? TransferState.Preparing)?.step) {
                        TransferState.Step.WIFI -> stringResource(R.string.send_connecting_wifi)
                        TransferState.Step.HANDSHAKE -> stringResource(R.string.send_handshake)
                        else -> stringResource(R.string.receive_preparing)
                    },
                )
            }
        }
        is TransferState.Listening -> ReceiveQr(s.qr, s.band, onHome, dropped = s.dropped, onScanSender = if (FeatureFlags.broadcast(Settings.get(ctx).state.collectAsStateWithLifecycle().value)) onScanSender else null, notHost = notHost)
        is TransferState.AwaitingAccept -> {
            ReceiveQr(null, "", onHome)
            IncomingDialog(s.manifest) { accept, trust -> TransferController.accept(ctx, accept, trust) }
        }
        is TransferState.Running -> TransferView(s.direction, s.peer, s.band, s.snapshot, onHome, onMinimize = onMinimize, encrypted = s.encrypted)
        is TransferState.Finished -> FinishedView(s, onHome, onMore = { TransferController.continueReceiving() })
        is TransferState.Failed -> FailedView(s.message, s.retryable, onHome)
        is TransferState.Broadcasting -> Screen {
            TopBar(stringResource(R.string.home_receive), onBack = onHome)
            Centered { Spinner(stringResource(R.string.send_preparing)) }
        }
    }
}

@Composable
private fun ReceiveQr(qr: QrPayload?, band: String, onHome: () -> Unit, dropped: Boolean = false, onScanSender: (() -> Unit)? = null, notHost: Boolean = false) {
    val c = MaterialTheme.colorScheme
    val x = MaterialTheme.extras
    val bmp = remember(qr) { qr?.let { qrBitmap(it.encode()) } }
    Screen {
        TopBar(stringResource(R.string.home_receive), onBack = onHome)
        // Scrolls: with large text the network card and the buttons don't fit on a small phone.
        Column(
            Modifier.fillMaxWidth().weight(1f).verticalScroll(rememberScrollState()).padding(horizontal = 24.dp),
            horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(20.dp),
        ) {
            Spacer(Modifier.height(4.dp))
            Text(stringResource(R.string.receive_scan_hint), style = MaterialTheme.typography.bodyLarge, color = c.onSurfaceVariant, textAlign = TextAlign.Center)
            Box(
                Modifier.fillMaxWidth(0.76f).aspectRatio(1f).clip(RoundedCornerShape(24.dp)).background(Color.White).padding(20.dp),
                contentAlignment = Alignment.Center,
            ) {
                if (bmp != null) Image(bmp.asImageBitmap(), contentDescription = null, Modifier.fillMaxSize()) else CircularProgressIndicator()
            }
            if (qr != null) {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    val good = band != "2.4GHz"
                    TwinkleChip(band, if (good) ChipTone.Ok else ChipTone.Warn, leading = TwinkleIcons.Wifi)
                    TwinkleChip(stringResource(R.string.chip_encrypted), ChipTone.Neutral, leading = TwinkleIcons.Lock)
                }
                TwinkleCard(Modifier.fillMaxWidth()) {
                    Column(Modifier.fillMaxWidth().padding(12.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text(stringResource(R.string.receive_network_name), style = MaterialTheme.typography.bodySmall, color = c.onSurfaceVariant)
                        Text(qr.ssid, fontFamily = FontFamily.Monospace, style = MaterialTheme.typography.titleMedium)
                        Text(stringResource(R.string.receive_network_note), style = MaterialTheme.typography.bodySmall, color = c.onSurfaceVariant)
                    }
                }
                if (band == "2.4GHz") InfoBanner(stringResource(R.string.receive_band_warn), ChipTone.Warn)
            }
            Spacer(Modifier.height(4.dp))
            if (dropped) {
                InfoBanner(stringResource(R.string.receive_dropped), ChipTone.Warn)
            } else {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    Box(Modifier.size(10.dp).clip(CircleShape).background(c.primary))
                    Text(stringResource(R.string.receive_waiting), color = c.onSurfaceVariant)
                }
            }
            if (onScanSender != null) {
                if (notHost) Text(stringResource(R.string.receive_not_host), color = c.error, style = MaterialTheme.typography.bodySmall, textAlign = TextAlign.Center)
                TwinkleButton(stringResource(R.string.receive_scan_sender), onScanSender, kind = ButtonKind.Tonal, height = 52, leading = TwinkleIcons.Qr)
            }
            TwinkleButton(stringResource(R.string.transfer_cancel), onHome, kind = ButtonKind.Outlined, height = 52, modifier = Modifier.padding(bottom = 24.dp))
        }
    }
}

// ---------- Send ----------

@Composable
fun SendScreen(onHome: () -> Unit, onMinimize: () -> Unit = onHome) {
    val ctx = LocalContext.current
    val c = MaterialTheme.colorScheme
    val state by TransferController.state.collectAsStateWithLifecycle()
    var files by remember { mutableStateOf<List<PickedFile>>(emptyList()) }
    var qr by remember { mutableStateOf<QrPayload?>(TransferController.openSendSession) }
    var scanError by remember { mutableStateOf(false) }
    // Screen-level back: the picker / radar / broadcast screens install their own handlers on top of this one.
    BackHandler { if (state is TransferState.Running) onMinimize() else onHome() }

    // Files handed over by the system share sheet.
    val intake by TransferController.shareIntake.collectAsStateWithLifecycle()
    LaunchedEffect(intake) {
        if (intake.isNotEmpty()) { files = intake; TransferController.shareIntake.value = emptyList() }
    }

    val scan = rememberLauncherForActivityResult(ScanContract()) { result ->
        val payload = result.contents?.let { QrPayload.decode(it) }
        if (payload == null) { if (result.contents != null) scanError = true } else qr = payload
    }
    val wifiOn = rememberWifiOn()
    LaunchedEffect(qr, files, wifiOn) {
        val q = qr
        if (wifiOn && q != null && files.isNotEmpty() && state is TransferState.Idle) {
            TransferService.start(ctx)
            TransferController.startSending(ctx, q, files)
        }
    }

    val launchScan = {
        scanError = false
        scan.launch(ScanOptions().apply { setDesiredBarcodeFormats(ScanOptions.QR_CODE); setBeepEnabled(false); setOrientationLocked(false); setPrompt(""); setCaptureActivity(ScanActivity::class.java) })
    }

    when (val s = state) {
        // Step 1: pick files in-app. Step 2: choose the receiver (radar or QR).
        // Every way of sending runs over Wi-Fi: say so up front rather than after the files and the receiver are chosen.
        is TransferState.Idle -> if (!wifiOn) Screen {
            TopBar(stringResource(R.string.home_send), onBack = onHome)
            Centered { WifiOffNotice() }
        } else if (files.isEmpty()) PickerScreen(onBack = onHome, onDone = { files = it })
        else DiscoverScreen(
            fileCount = files.size,
            onBack = { files = emptyList() },
            onScanQr = launchScan,
            onPicked = { qr = it },
            error = if (scanError) stringResource(R.string.send_bad_qr) else null,
            onBroadcast = { TransferService.start(ctx); TransferController.startBroadcast(ctx, files) },
            onPickedAware = { id -> TransferService.start(ctx); TransferController.startSendingAware(ctx, id, files) },
        )
        is TransferState.Broadcasting -> BroadcastScreen(s, files.size, onFinish = onHome)
        is TransferState.Preparing -> Screen {
            TopBar(stringResource(R.string.home_send), onBack = onHome)
            Centered {
                Spinner(
                    when (s.step) {
                        TransferState.Step.WIFI -> stringResource(R.string.send_connecting_wifi)
                        TransferState.Step.PREPARE -> stringResource(R.string.send_preparing)
                        TransferState.Step.WAITING_APPROVAL -> stringResource(R.string.discover_waiting)
                        TransferState.Step.RECONNECT -> stringResource(R.string.send_reconnecting, s.attempt, s.maxAttempts)
                        else -> stringResource(R.string.send_handshake)
                    },
                )
            }
        }
        is TransferState.Running -> TransferView(s.direction, s.peer, s.band, s.snapshot, onHome, onMinimize = onMinimize, encrypted = s.encrypted)
        is TransferState.Finished -> FinishedView(s, onHome, onMore = { TransferController.prepareNextSend(); files = emptyList() })
        is TransferState.Failed -> FailedView(s.message, s.retryable, onHome)
        else -> Screen {
            TopBar(stringResource(R.string.home_send), onBack = onHome)
            Centered { Spinner(stringResource(R.string.send_preparing)) }
        }
    }
}

@Composable
private fun WifiOffNotice() {
    val ctx = LocalContext.current
    RadioOffNotice(
        TwinkleIcons.Wifi, stringResource(R.string.wifi_off_title), stringResource(R.string.wifi_off_body),
        stringResource(R.string.wifi_turn_on), onAction = { Radios.openWifi(ctx) },
    )
}

// ---------- Transfer ----------

/** [onCancel] stops the transfer; [onMinimize] (top-bar back) leaves it running and returns home. */
@Composable
fun TransferView(direction: Direction, peer: String, band: String, snap: Snapshot, onCancel: () -> Unit, onMinimize: () -> Unit = onCancel, encrypted: Boolean = true) {
    val c = MaterialTheme.colorScheme
    val x = MaterialTheme.extras
    val history = remember { mutableStateListOf<Float>() }
    LaunchedEffect(snap.elapsedMs) {
        history.add((snap.speedBps / (1024 * 1024)).toFloat())
        if (history.size > 40) history.removeAt(0)
    }
    val mb = snap.speedBps / (1024 * 1024)
    val speedText = if (mb >= 10) "%.0f".format(mb) else "%.1f".format(mb)

    Screen {
        // Back here minimizes: the transfer keeps running and Home shows the live strip.
        TopBar(
            title = peer,
            subtitle = stringResource(if (direction == Direction.SEND) R.string.transfer_sending_to else R.string.transfer_receiving_from),
            onBack = onMinimize,
        ) {
            if (encrypted && band != "USB") TwinkleChip(stringResource(R.string.chip_encrypted), ChipTone.Ok, leading = TwinkleIcons.Lock)
        }

        Column(Modifier.padding(horizontal = 24.dp).padding(top = 12.dp)) {
            Row(verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(speedText, style = MaterialTheme.typography.displayLarge, color = c.primary)
                Text("MB/s", style = MaterialTheme.typography.titleLarge, color = c.onSurfaceVariant, modifier = Modifier.padding(bottom = 10.dp))
            }
            Sparkline(history)
        }

        Column(Modifier.padding(horizontal = 24.dp).padding(top = 12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            ThickProgress(snap.fraction)
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.Bottom) {
                Text("${formatBytes(snap.bytesDone)} / ${formatBytes(snap.bytesTotal)}", style = MaterialTheme.typography.titleMedium)
                Text(stringResource(R.string.transfer_eta, formatDuration(snap.etaSec)), style = MaterialTheme.typography.bodySmall, color = c.onSurfaceVariant)
            }
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                TwinkleChip(band, if (band == "2.4GHz") ChipTone.Warn else ChipTone.Ok)
                TwinkleChip(stringResource(R.string.transfer_streams, snap.streams), ChipTone.Accent)
                if (snap.bytesByKind.size > 1) TwinkleChip(stringResource(R.string.cable_multipath), ChipTone.Ok)
                else if (encrypted && band != "USB") TwinkleChip("AES-256-GCM", ChipTone.Neutral)
            }
        }

        val doneCount = snap.files.count { it.skipped || it.done >= it.size }
        // Each file's own speed, for its time left (several files move at once, one per stream).
        val rates = remember { FileRates() }
        // Safe on every recomposition: a repeated snapshot (same elapsedMs) changes nothing.
        rates.update(snap.files, snap.elapsedMs)
        Box(Modifier.padding(horizontal = 24.dp).padding(top = 22.dp, bottom = 8.dp)) {
            SectionLabel(stringResource(R.string.transfer_files), "$doneCount / ${snap.files.size}")
        }
        LazyColumn(Modifier.weight(1f).padding(horizontal = 24.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            items(snap.files, key = { it.id }) { f ->
                val done = !f.skipped && f.size > 0 && f.done >= f.size
                val frac = if (f.size == 0L) 1f else (f.done.toDouble() / f.size).toFloat()
                val active = !f.skipped && !done
                val trailing = when {
                    f.skipped -> stringResource(R.string.transfer_skipped)
                    done -> formatBytes(f.size)
                    else -> "${(frac * 100).toInt()}%"
                }
                val eta = if (active) rates.etaSec(f) else -1L
                FileRow(
                    f.name, trailing, frac, iconFor(f.name), done, f.skipped,
                    // How much of this file has arrived, and how long it still needs.
                    detailStart = if (active) "${formatBytes(f.done)} / ${formatBytes(f.size)}" else null,
                    detailEnd = when {
                        !active -> null
                        rates.isWaiting(f) -> stringResource(R.string.transfer_file_waiting)
                        eta >= 0 -> stringResource(R.string.transfer_eta, formatDuration(eta))
                        else -> "…"
                    },
                )
            }
        }
        Box(Modifier.padding(horizontal = 24.dp).padding(top = 12.dp, bottom = 24.dp)) {
            TwinkleButton(stringResource(R.string.transfer_stop), onCancel, kind = ButtonKind.Danger, height = 52)
        }
    }
}

private fun iconFor(name: String) = when (name.substringAfterLast('.', "").lowercase()) {
    "jpg", "jpeg", "png", "heic", "webp", "gif" -> TwinkleIcons.Image
    "mp4", "mkv", "mov", "avi", "webm" -> TwinkleIcons.Video
    else -> TwinkleIcons.File
}

// ---------- Finished / Failed ----------

@Composable
fun FinishedView(s: TransferState.Finished, onHome: () -> Unit, onMore: (() -> Unit)? = null) {
    val c = MaterialTheme.colorScheme
    val x = MaterialTheme.extras
    val skipped = s.snapshot.files.count { it.skipped }
    BackHandler { onHome() }
    Screen {
        Column(Modifier.fillMaxSize().padding(horizontal = 24.dp, vertical = 24.dp), horizontalAlignment = Alignment.CenterHorizontally) {
            Spacer(Modifier.height(64.dp))
            Box(Modifier.size(96.dp).clip(CircleShape).background(x.okSoft), contentAlignment = Alignment.Center) {
                Icon(TwinkleIcons.Check, contentDescription = null, tint = x.ok, modifier = Modifier.size(46.dp))
            }
            Spacer(Modifier.height(16.dp))
            Text(stringResource(R.string.transfer_done), style = MaterialTheme.typography.headlineMedium)
            Spacer(Modifier.height(8.dp))
            Text(
                stringResource(R.string.transfer_summary, formatBytes(s.snapshot.bytesDone), formatDuration(s.snapshot.elapsedMs / 1000), formatSpeed(s.snapshot.avgBps)),
                color = c.onSurfaceVariant, textAlign = TextAlign.Center, style = MaterialTheme.typography.bodyLarge,
            )
            Spacer(Modifier.height(36.dp))
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Stat(s.snapshot.files.size.toString(), stringResource(R.string.stat_files), Modifier.weight(1f))
                Stat(skipped.toString(), stringResource(R.string.stat_skipped), Modifier.weight(1f))
                Stat(formatSpeed(s.snapshot.avgBps), stringResource(R.string.stat_avg), Modifier.weight(1f), tint = c.primary)
            }
            if (s.incomplete > 0) {
                Spacer(Modifier.height(14.dp))
                Text(stringResource(R.string.transfer_incomplete, s.incomplete), color = c.error)
            }
            val received by TransferController.installables.collectAsStateWithLifecycle()
            if (s.direction == Direction.RECEIVE && received.isNotEmpty()) {
                Spacer(Modifier.height(16.dp))
                received.take(5).forEach { InstallButton(it, Modifier.padding(bottom = 8.dp)) }
            }
            val p = s.snapshot.profileMs
            if (p.isNotEmpty() && s.snapshot.streams > 0) {
                // Stage times are summed across streams; divide by streams for wall-clock-ish seconds.
                val n = s.snapshot.streams
                fun sec(k: String) = "%.1f".format((p[k] ?: 0L) / 1000.0 / n)
                val line = if (s.direction == Direction.SEND)
                    stringResource(R.string.profile_send, sec("read"), sec("net"), n)
                else stringResource(R.string.profile_receive, sec("net"), sec("write"), n)
                Spacer(Modifier.height(12.dp))
                Text(line, style = MaterialTheme.typography.bodySmall, color = c.onSurfaceVariant, textAlign = TextAlign.Center)
            }
            Spacer(Modifier.weight(1f))
            if (s.sessionOpen && onMore != null) {
                Text(stringResource(R.string.session_open, s.peer), style = MaterialTheme.typography.bodySmall, color = c.onSurfaceVariant)
                Spacer(Modifier.height(10.dp))
                TwinkleButton(stringResource(if (s.direction == Direction.SEND) R.string.send_more else R.string.receive_more), onMore)
                Spacer(Modifier.height(10.dp))
                TwinkleButton(stringResource(R.string.back_to_home), onHome, kind = ButtonKind.Outlined, height = 52)
            } else {
                TwinkleButton(stringResource(R.string.back_to_home), onHome)
            }
        }
    }
}

@Composable
private fun Stat(value: String, label: String, modifier: Modifier = Modifier, tint: Color = MaterialTheme.colorScheme.onSurface) {
    TwinkleCard(modifier) {
        Column(Modifier.fillMaxWidth().padding(vertical = 14.dp, horizontal = 8.dp), horizontalAlignment = Alignment.CenterHorizontally) {
            Text(value, style = MaterialTheme.typography.titleLarge, color = tint, maxLines = 1)
            Text(label, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@Composable
fun FailedView(message: String, retryable: Boolean, onHome: () -> Unit) {
    val c = MaterialTheme.colorScheme
    val ctx = LocalContext.current
    BackHandler { onHome() }
    Screen {
        Column(Modifier.fillMaxSize().padding(24.dp), horizontalAlignment = Alignment.CenterHorizontally) {
            Spacer(Modifier.height(64.dp))
            Box(Modifier.size(96.dp).clip(CircleShape).background(c.errorContainer), contentAlignment = Alignment.Center) {
                Icon(TwinkleIcons.Warning, contentDescription = null, tint = c.error, modifier = Modifier.size(44.dp))
            }
            Spacer(Modifier.height(16.dp))
            Text(stringResource(R.string.transfer_failed), style = MaterialTheme.typography.headlineMedium, color = c.error)
            Spacer(Modifier.height(8.dp))
            Text(message, color = c.onSurfaceVariant, textAlign = TextAlign.Center)
            if (retryable) {
                Spacer(Modifier.height(12.dp))
                Text(stringResource(R.string.failed_kept), color = c.onSurfaceVariant, textAlign = TextAlign.Center, style = MaterialTheme.typography.bodySmall)
            }
            Spacer(Modifier.weight(1f))
            if (retryable) {
                TwinkleButton(stringResource(R.string.retry), { TransferController.retry(ctx) })
                Spacer(Modifier.height(10.dp))
                TwinkleButton(stringResource(R.string.back_to_home), onHome, kind = ButtonKind.Outlined, height = 52)
            } else {
                TwinkleButton(stringResource(R.string.back_to_home), onHome)
            }
        }
    }
}

// ---------- Small helpers ----------

@Composable
fun Centered(content: @Composable () -> Unit) {
    Column(
        Modifier.fillMaxSize().padding(24.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp, Alignment.CenterVertically),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) { content() }
}

@Composable
fun Spinner(label: String) {
    CircularProgressIndicator()
    if (label.isNotEmpty()) Text(label, color = MaterialTheme.colorScheme.onSurfaceVariant)
}
