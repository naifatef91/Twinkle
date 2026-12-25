package app.twinkle.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.path
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.twinkle.Direction
import app.twinkle.R
import app.twinkle.TransferController
import app.twinkle.TransferState
import kotlinx.coroutines.launch
import app.twinkle.data.HistoryStore
import android.widget.Toast
import app.twinkle.BuildConfig
import app.twinkle.FeatureFlags
import app.twinkle.data.Settings
import app.twinkle.data.ThemeChoice
import app.twinkle.data.TransferRecord
import app.twinkle.ui.theme.extras
import java.text.DateFormat
import java.util.Calendar
import java.util.Date

// ---------- History ----------

@Composable
fun HistoryScreen(onBack: () -> Unit, onReceive: () -> Unit) {
    val ctx = LocalContext.current
    val c = MaterialTheme.colorScheme
    val records by HistoryStore.get(ctx).records.collectAsStateWithLifecycle()
    var confirmClear by remember { mutableStateOf(false) }
    BackHandler { onBack() }

    if (confirmClear) {
        AlertDialog(
            onDismissRequest = { confirmClear = false },
            title = { Text(stringResource(R.string.history_clear)) },
            text = { Text(stringResource(R.string.history_clear_confirm)) },
            confirmButton = {
                TextButton(onClick = { HistoryStore.get(ctx).clear(); confirmClear = false }) { Text(stringResource(R.string.history_clear), color = c.error) }
            },
            dismissButton = { TextButton(onClick = { confirmClear = false }) { Text(stringResource(R.string.cancel)) } },
        )
    }

    Column(Modifier.fillMaxSize().safeDrawingPadding()) {
        TopBar(stringResource(R.string.history_title), onBack = onBack) {
            if (records.isNotEmpty()) TextButton(onClick = { confirmClear = true }) { Text(stringResource(R.string.history_clear), color = c.error) }
        }
        OrphanCard()

        if (records.isEmpty()) {
            Column(Modifier.fillMaxSize().padding(32.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
                Icon(TwinkleIcons.Bolt, contentDescription = null, tint = c.outline, modifier = Modifier.size(56.dp))
                Spacer(Modifier.height(12.dp))
                Text(stringResource(R.string.history_empty), color = c.onSurfaceVariant, textAlign = TextAlign.Center)
            }
            return
        }

        Row(Modifier.fillMaxWidth().padding(horizontal = 24.dp, vertical = 8.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            StatTile(formatBytes(records.sumOf { it.bytes }), stringResource(R.string.history_total), Modifier.weight(1f))
            StatTile(records.size.toString(), stringResource(R.string.history_count), Modifier.weight(1f))
            StatTile(formatSpeed(records.maxOf { it.avgBps }), stringResource(R.string.history_best), Modifier.weight(1f), accent = true)
        }

        val grouped = records.groupBy { dayLabel(ctx, it.startedAt) }
        LazyColumn(Modifier.weight(1f).padding(horizontal = 24.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            grouped.forEach { (day, items) ->
                item(key = "day-$day") {
                    Text(day, style = MaterialTheme.typography.labelSmall, color = c.onSurfaceVariant, modifier = Modifier.padding(top = 14.dp, bottom = 2.dp, start = 4.dp))
                }
                items(items, key = { it.id }) { r -> HistoryRow(r, onReceive) }
            }
            item { Spacer(Modifier.height(24.dp)) }
        }
    }
}

@Composable
private fun StatTile(value: String, label: String, modifier: Modifier = Modifier, accent: Boolean = false) {
    val c = MaterialTheme.colorScheme
    TwinkleCard(modifier) {
        Column(Modifier.fillMaxWidth().padding(12.dp), horizontalAlignment = Alignment.CenterHorizontally) {
            Text(value, style = MaterialTheme.typography.titleLarge, color = if (accent) c.primary else c.onSurface, maxLines = 1)
            Text(label, style = MaterialTheme.typography.bodySmall, color = c.onSurfaceVariant)
        }
    }
}

@Composable
fun HistoryRow(r: TransferRecord, onResume: (() -> Unit)? = null) {
    val c = MaterialTheme.colorScheme
    val x = MaterialTheme.extras
    val incoming = r.direction == Direction.RECEIVE
    val tint = if (!r.complete) x.warnSoft else null
    TwinkleCard(Modifier.fillMaxWidth(), tint = tint) {
      Column {
        Row(Modifier.padding(horizontal = 14.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            IconBadge(
                if (incoming) TwinkleIcons.ArrowDown else TwinkleIcons.ArrowUp,
                bg = when { !r.complete -> x.warnSoft; incoming -> x.okSoft; else -> c.primaryContainer },
                fg = when { !r.complete -> x.warn; incoming -> x.ok; else -> c.primary },
            )
            Column(Modifier.weight(1f)) {
                Text(stringResource(if (incoming) R.string.history_from else R.string.history_to, r.peer), style = MaterialTheme.typography.bodyLarge, fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(
                    if (r.complete) stringResource(R.string.history_line, r.fileCount, formatBytes(r.bytes), timeLabel(r.startedAt))
                    else stringResource(R.string.history_incomplete, r.incomplete, formatBytes(r.bytes)),
                    style = MaterialTheme.typography.bodySmall,
                    color = if (r.complete) c.onSurfaceVariant else x.warn,
                )
            }
            if (!r.complete && incoming && onResume != null) {
                TwinkleButton(stringResource(R.string.history_resume), onResume, kind = ButtonKind.Tonal, height = 44, fillWidth = false)
            } else {
                Text(formatSpeed(r.avgBps), style = MaterialTheme.typography.labelMedium, color = if (incoming) x.ok else c.primary)
            }
        }
        if (incoming) r.installables.forEach { InstallButton(it, Modifier.padding(start = 14.dp, end = 14.dp, bottom = 12.dp)) }
      }
    }
}

private fun dayLabel(ctx: android.content.Context, at: Long): String {
    val now = Calendar.getInstance()
    val then = Calendar.getInstance().apply { timeInMillis = at }
    val sameDay = now.get(Calendar.YEAR) == then.get(Calendar.YEAR) && now.get(Calendar.DAY_OF_YEAR) == then.get(Calendar.DAY_OF_YEAR)
    if (sameDay) return ctx.getString(R.string.day_today)
    now.add(Calendar.DAY_OF_YEAR, -1)
    val yesterday = now.get(Calendar.YEAR) == then.get(Calendar.YEAR) && now.get(Calendar.DAY_OF_YEAR) == then.get(Calendar.DAY_OF_YEAR)
    if (yesterday) return ctx.getString(R.string.day_yesterday)
    return DateFormat.getDateInstance(DateFormat.MEDIUM).format(Date(at))
}

private fun timeLabel(at: Long): String = DateFormat.getTimeInstance(DateFormat.SHORT).format(Date(at))

// ---------- Settings ----------

@Composable
fun SettingsScreen(onBack: () -> Unit, onOpen: (String) -> Unit) {
    val ctx = LocalContext.current
    val c = MaterialTheme.colorScheme
    val settings = Settings.get(ctx)
    val s by settings.state.collectAsStateWithLifecycle()
    var editingName by remember { mutableStateOf(false) }
    var versionTaps by remember { mutableStateOf(0) }
    BackHandler { onBack() }

    if (editingName) {
        DeviceNameDialog(
            current = s.deviceName,
            onDismiss = { editingName = false },
            onSave = { newName ->
                Settings.get(ctx).update { it.copy(deviceName = newName.trim().ifBlank { it.deviceName }) }
                editingName = false
            },
        )
    }

    Column(Modifier.fillMaxSize().safeDrawingPadding()) {
        TopBar(stringResource(R.string.settings_title), onBack = onBack)

        LazyColumn(Modifier.weight(1f).padding(horizontal = 24.dp)) {
            item { SectionHeader(stringResource(R.string.settings_device)) }
            item {
                TwinkleCard(Modifier.fillMaxWidth()) {
                    Column {
                        SettingRow(stringResource(R.string.settings_name), stringResource(R.string.settings_name_hint), onClick = { editingName = true }) {
                            Text(
                                s.deviceName,
                                style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.Medium, color = c.primary,
                                maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.widthIn(max = 160.dp),
                            )
                            Icon(EditIcon, contentDescription = stringResource(R.string.settings_name_edit), tint = c.onSurfaceVariant, modifier = Modifier.size(18.dp))
                        }
                        HorizontalDivider(color = c.outline)
                        SettingRow(stringResource(R.string.settings_folder), "Download/Twinkle", mono = true) {}
                    }
                }
            }

            item { SectionHeader(stringResource(R.string.settings_transfer)) }
            item {
                TwinkleCard(Modifier.fillMaxWidth()) {
                    Column {
                        SettingRow(stringResource(R.string.settings_auto_accept), stringResource(R.string.settings_auto_accept_hint), onClick = { settings.update { it.copy(autoAcceptTrusted = !it.autoAcceptTrusted) } }) {
                            TwinkleSwitch(s.autoAcceptTrusted, stringResource(R.string.settings_auto_accept)) { v -> settings.update { it.copy(autoAcceptTrusted = v) } }
                        }
                        HorizontalDivider(color = c.outline)
                        SettingRow(stringResource(R.string.settings_skip), stringResource(R.string.settings_skip_hint), onClick = { settings.update { it.copy(skipExisting = !it.skipExisting) } }) {
                            TwinkleSwitch(s.skipExisting, stringResource(R.string.settings_skip)) { v -> settings.update { it.copy(skipExisting = v) } }
                        }
                        HorizontalDivider(color = c.outline)
                        SettingRow(stringResource(R.string.settings_5ghz), stringResource(R.string.settings_5ghz_hint), onClick = { settings.update { it.copy(prefer5GHz = !it.prefer5GHz) } }) {
                            TwinkleSwitch(s.prefer5GHz, stringResource(R.string.settings_5ghz)) { v -> settings.update { it.copy(prefer5GHz = v) } }
                        }
                        HorizontalDivider(color = c.outline)
                        SettingRow(stringResource(R.string.settings_disk_writers), stringResource(R.string.settings_disk_writers_hint)) {
                            Segmented(options = listOf(2 to "2", 4 to "4", 6 to "6", 8 to "8"), selected = s.diskWriters) { v -> settings.update { it.copy(diskWriters = v) } }
                        }
                        SettingRow(stringResource(R.string.settings_streams), stringResource(R.string.settings_streams_hint)) {
                            Segmented(options = listOf(4 to "4", 6 to "6", 8 to "8"), selected = s.streams) { v -> settings.update { it.copy(streams = v) } }
                        }
                        HorizontalDivider(color = c.outline)
                        // Opens the system battery-optimisation list (no special permission needed); some makers kill
                        // background transfers unless the app is set to "Unrestricted" there.
                        SettingRow(stringResource(R.string.settings_battery), stringResource(R.string.settings_battery_hint)) {
                            TextButton(onClick = {
                                val ok = runCatching { ctx.startActivity(android.content.Intent(android.provider.Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)) }.isSuccess
                                if (!ok) runCatching { ctx.startActivity(android.content.Intent(android.provider.Settings.ACTION_SETTINGS)) }
                            }) { Text(stringResource(R.string.settings_battery_open), color = c.primary) }
                        }
                        HorizontalDivider(color = c.outline)
                        SettingRow(stringResource(R.string.settings_benchmark), stringResource(R.string.settings_benchmark_hint), onClick = { settings.update { it.copy(benchmarkPlain = !it.benchmarkPlain) } }) {
                            TwinkleSwitch(s.benchmarkPlain, stringResource(R.string.settings_benchmark)) { v -> settings.update { it.copy(benchmarkPlain = v) } }
                        }
                    }
                }
            }

            item { SectionHeader(stringResource(R.string.settings_trusted)) }
            item {
                TwinkleCard(Modifier.fillMaxWidth()) {
                    Column {
                        if (s.trustedDevices.isEmpty()) {
                            Text(stringResource(R.string.settings_trusted_empty), style = MaterialTheme.typography.bodySmall, color = c.onSurfaceVariant, modifier = Modifier.padding(14.dp))
                        }
                        s.trustedDevices.forEachIndexed { i, d ->
                            if (i > 0) HorizontalDivider(color = c.outline)
                            SettingRow(d, null) {
                                TextButton(onClick = { settings.untrust(d) }) { Text(stringResource(R.string.settings_remove), color = c.error) }
                            }
                        }
                    }
                }
            }

            item { SectionHeader(stringResource(R.string.settings_appearance)) }
            item {
                TwinkleCard(Modifier.fillMaxWidth()) {
                    SettingRow(stringResource(R.string.settings_theme), null) {
                        Segmented(
                            options = listOf(ThemeChoice.SYSTEM to stringResource(R.string.theme_system), ThemeChoice.LIGHT to stringResource(R.string.theme_light), ThemeChoice.DARK to stringResource(R.string.theme_dark)),
                            selected = s.theme,
                        ) { v -> settings.update { it.copy(theme = v) } }
                    }
                }
            }

            // Play build: updates through Google Play. Website build: through the website's version.json.
            item { SectionHeader(stringResource(R.string.upd_section)) }
            item { UpdateCard() }

            item { SectionHeader(stringResource(R.string.settings_about_section)) }
            item {
                TwinkleCard(Modifier.fillMaxWidth()) {
                    Column {
                        LinkRow(stringResource(R.string.settings_about_app)) { onOpen("about") }
                        HorizontalDivider(color = c.outline)
                        LinkRow(stringResource(R.string.settings_privacy)) { onOpen("privacy") }
                        HorizontalDivider(color = c.outline)
                        LinkRow(stringResource(R.string.settings_terms)) { onOpen("terms") }
                        HorizontalDivider(color = c.outline)
                        // Seven taps on the version unlock the experimental switch below, like Android's own developer options.
                        Row(
                            Modifier.fillMaxWidth().heightIn(min = 48.dp).clickable {
                                if (FeatureFlags.experimental(s)) {
                                    Toast.makeText(ctx, ctx.getString(R.string.dev_already), Toast.LENGTH_SHORT).show()
                                } else {
                                    val tap = FeatureFlags.registerTap(versionTaps)
                                    versionTaps = tap.taps
                                    if (tap.unlocked) {
                                        settings.update { it.copy(experimental = true) }
                                        Toast.makeText(ctx, ctx.getString(R.string.dev_unlocked), Toast.LENGTH_LONG).show()
                                    } else if (tap.showCountdown) {
                                        Toast.makeText(ctx, ctx.getString(R.string.dev_taps_left, tap.left), Toast.LENGTH_SHORT).show()
                                    }
                                }
                            }.padding(horizontal = 16.dp, vertical = 12.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Text(stringResource(R.string.settings_version), Modifier.weight(1f), style = MaterialTheme.typography.bodyLarge)
                            Text(BuildConfig.VERSION_NAME, style = MaterialTheme.typography.bodyMedium, color = c.onSurfaceVariant)
                        }
                    }
                }
            }
            if (FeatureFlags.experimental(s)) {
                item { SectionHeader(stringResource(R.string.dev_section)) }
                item {
                    TwinkleCard(Modifier.fillMaxWidth()) {
                        SettingRow(stringResource(R.string.dev_experimental), stringResource(R.string.dev_experimental_hint), onClick = { if (!FeatureFlags.shippedToEveryone) settings.update { it.copy(experimental = !it.experimental) } }) {
                            TwinkleSwitch(s.experimental || FeatureFlags.shippedToEveryone, stringResource(R.string.dev_experimental)) { on -> if (!FeatureFlags.shippedToEveryone) settings.update { it.copy(experimental = on) } }
                        }
                    }
                }
            }
            item {
                Text(
                    stringResource(R.string.settings_about, BuildConfig.VERSION_NAME),
                    style = MaterialTheme.typography.bodySmall, color = c.onSurfaceVariant, textAlign = TextAlign.Center,
                    modifier = Modifier.fillMaxWidth().padding(vertical = 24.dp),
                )
            }
        }
    }
}

/** Edit the device name in a dialog: pre-filled, text selected, Save / Cancel. */
@Composable
private fun DeviceNameDialog(current: String, onDismiss: () -> Unit, onSave: (String) -> Unit) {
    var value by remember { mutableStateOf(TextFieldValue(current, TextRange(0, current.length))) }
    val focus = remember { FocusRequester() }
    LaunchedEffect(Unit) { focus.requestFocus() }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(R.string.settings_name_dialog_title)) },
        text = {
            OutlinedTextField(
                value = value,
                onValueChange = { value = it },
                singleLine = true,
                label = { Text(stringResource(R.string.settings_name)) },
                modifier = Modifier.fillMaxWidth().focusRequester(focus),
            )
        },
        confirmButton = { TextButton(onClick = { onSave(value.text) }) { Text(stringResource(R.string.save)) } },
        dismissButton = { TextButton(onClick = onDismiss) { Text(stringResource(R.string.cancel)) } },
    )
}

/** A navigation row: title plus a trailing chevron. */
@Composable
private fun LinkRow(title: String, onClick: () -> Unit) {
    SettingRow(title, null, onClick = onClick) {
        Icon(TwinkleIcons.Next, contentDescription = null, tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.size(20.dp))
    }
}

/** Small pencil glyph for the editable name row (kept local so Icons.kt stays untouched). */
private val EditIcon: ImageVector by lazy {
    ImageVector.Builder(name = "edit", defaultWidth = 24.dp, defaultHeight = 24.dp, viewportWidth = 24f, viewportHeight = 24f).apply {
        path(fill = null, stroke = SolidColor(Color.Black), strokeLineWidth = 2f, strokeLineCap = StrokeCap.Round, strokeLineJoin = StrokeJoin.Round) {
            moveTo(4f, 20f); horizontalLineTo(8f); lineTo(18.5f, 9.5f); lineTo(14.5f, 5.5f); lineTo(4f, 16f); close()
            moveTo(12.5f, 7.5f); lineTo(16.5f, 11.5f)
        }
    }.build()
}

@Composable
private fun SectionHeader(text: String) {
    Text(text, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(top = 16.dp, bottom = 6.dp, start = 4.dp))
}

@Composable
private fun SettingRow(title: String, subtitle: String?, mono: Boolean = false, onClick: (() -> Unit)? = null, trailing: @Composable () -> Unit) {
    val c = MaterialTheme.colorScheme
    val base = if (onClick != null) Modifier.fillMaxWidth().clickable(onClick = onClick) else Modifier.fillMaxWidth()
    Row(base.padding(horizontal = 14.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Column(Modifier.weight(1f)) {
            Text(title, style = MaterialTheme.typography.bodyLarge, fontWeight = FontWeight.Medium)
            if (subtitle != null) Text(subtitle, style = MaterialTheme.typography.bodySmall, color = c.onSurfaceVariant, fontFamily = if (mono) FontFamily.Monospace else null)
        }
        trailing()
    }
}

// TwinkleSwitch lives in Components.kt.

@Composable
private fun <T> Segmented(options: List<Pair<T, String>>, selected: T, onSelect: (T) -> Unit) {
    val c = MaterialTheme.colorScheme
    Row(Modifier.clip(RoundedCornerShape(10.dp)).background(c.background).padding(3.dp), horizontalArrangement = Arrangement.spacedBy(2.dp)) {
        options.forEach { (value, label) ->
            val on = value == selected
            Box(
                Modifier.heightIn(min = 48.dp).widthIn(min = 48.dp).clip(RoundedCornerShape(8.dp)).background(if (on) c.surface else c.background)
                    .selectable(selected = on, role = Role.RadioButton) { onSelect(value) }
                    .padding(horizontal = 10.dp, vertical = 6.dp),
                contentAlignment = Alignment.Center,
            ) { Text(label, style = MaterialTheme.typography.labelMedium, color = if (on) c.onSurface else c.onSurfaceVariant) }
        }
    }
}

/**
 * Unfinished received files keep their full size reserved on the phone. This card appears only when some
 * exist and lets the user free that space; files untouched for 7 days are also removed at app start.
 */
@Composable
private fun OrphanCard() {
    val ctx = LocalContext.current
    val c = MaterialTheme.colorScheme
    val state by TransferController.state.collectAsStateWithLifecycle()
    var refresh by remember { mutableStateOf(0) }
    var confirm by remember { mutableStateOf(false) }
    val pending by androidx.compose.runtime.produceState(app.twinkle.engine.StateSweep(0, 0L), refresh) {
        value = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) { app.twinkle.engine.ReceiveStore.pending(app.twinkle.engine.ReceiveStore.stateDir(ctx)) }
    }
    if (pending.files == 0) return
    // Never delete under a transfer that may be writing into those files.
    val receiving = state is TransferState.Listening || state is TransferState.Running || state is TransferState.AwaitingAccept || state is TransferState.Preparing
    val scope = androidx.compose.runtime.rememberCoroutineScope()
    if (confirm) {
        AlertDialog(
            onDismissRequest = { confirm = false },
            title = { Text(stringResource(R.string.orphan_delete)) },
            text = { Text(stringResource(R.string.orphan_confirm, pending.files, formatBytes(pending.bytes))) },
            confirmButton = {
                TextButton(onClick = {
                    confirm = false
                    scope.launch { kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) { app.twinkle.engine.ReceiveStore.sweepOrphans(ctx, 0) }; refresh++ }
                }) { Text(stringResource(R.string.orphan_delete), color = c.error) }
            },
            dismissButton = { TextButton(onClick = { confirm = false }) { Text(stringResource(R.string.cancel)) } },
        )
    }
    TwinkleCard(Modifier.fillMaxWidth().padding(horizontal = 24.dp, vertical = 8.dp)) {
        Row(Modifier.padding(horizontal = 14.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Column(Modifier.weight(1f)) {
                Text(stringResource(R.string.orphan_title, pending.files), style = MaterialTheme.typography.bodyLarge, fontWeight = FontWeight.Medium)
                Text(stringResource(R.string.orphan_hint, formatBytes(pending.bytes)), style = MaterialTheme.typography.bodySmall, color = c.onSurfaceVariant)
            }
            TwinkleButton(stringResource(R.string.orphan_delete), { confirm = true }, kind = ButtonKind.Tonal, height = 44, fillWidth = false, enabled = !receiving)
        }
    }
}
