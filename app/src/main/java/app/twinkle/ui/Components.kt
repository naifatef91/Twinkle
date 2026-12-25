package app.twinkle.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Checkbox
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import kotlinx.coroutines.launch
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.DialogProperties
import app.twinkle.R
import app.twinkle.engine.TransferManifest
import app.twinkle.ui.theme.extras

/** Shared top bar: back button, title (+ optional subtitle), then any trailing controls. */
@Composable
fun TopBar(title: String, subtitle: String? = null, onBack: () -> Unit, trailing: @Composable RowScope.() -> Unit = {}) {
    Row(Modifier.fillMaxWidth().padding(start = 4.dp, end = 16.dp), verticalAlignment = Alignment.CenterVertically) {
        IconButton(onClick = onBack) { Icon(TwinkleIcons.Back, contentDescription = stringResource(R.string.back_home)) }
        Column(Modifier.weight(1f)) {
            Text(title, style = MaterialTheme.typography.headlineSmall, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (subtitle != null) Text(subtitle, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        trailing()
    }
}

enum class ButtonKind { Primary, Tonal, Outlined, Danger }

@Composable
fun TwinkleButton(
    text: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    kind: ButtonKind = ButtonKind.Primary,
    enabled: Boolean = true,
    height: Int = 56,
    leading: ImageVector? = null,
    fillWidth: Boolean = true,
) {
    val c = MaterialTheme.colorScheme
    val (bg, fg, border) = when (kind) {
        ButtonKind.Primary -> Triple(c.primary, c.onPrimary, Color.Transparent)
        ButtonKind.Tonal -> Triple(c.primaryContainer, c.onPrimaryContainer, Color.Transparent)
        ButtonKind.Outlined -> Triple(c.surface, c.onSurface, c.outline)
        ButtonKind.Danger -> Triple(c.surface, c.error, c.outline)
    }
    val shape = RoundedCornerShape(if (height >= 56) 16.dp else 14.dp)
    Row(
        modifier
            .then(if (fillWidth) Modifier.fillMaxWidth() else Modifier)
            .height(height.dp)
            .clip(shape)
            .background(if (enabled) bg else bg.copy(alpha = 0.5f))
            .border(1.5.dp, border, shape)
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
            .padding(horizontal = 20.dp),
        horizontalArrangement = Arrangement.Center,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (leading != null) {
            Icon(leading, contentDescription = null, tint = fg, modifier = Modifier.size(20.dp))
            Spacer(Modifier.width(10.dp))
        }
        Text(
            text, color = fg, maxLines = 1, overflow = TextOverflow.Ellipsis,
            style = if (height >= 56) MaterialTheme.typography.labelLarge else MaterialTheme.typography.titleMedium,
        )
    }
}

enum class ChipTone { Ok, Warn, Accent, Neutral }

@Composable
fun TwinkleChip(text: String, tone: ChipTone, modifier: Modifier = Modifier, leading: ImageVector? = null) {
    val c = MaterialTheme.colorScheme
    val x = MaterialTheme.extras
    val (bg, fg) = when (tone) {
        ChipTone.Ok -> x.okSoft to x.ok
        ChipTone.Warn -> x.warnSoft to x.warn
        ChipTone.Accent -> c.primaryContainer to c.onPrimaryContainer
        ChipTone.Neutral -> c.background to c.onSurfaceVariant
    }
    Row(
        modifier
            .clip(CircleShape)
            .background(bg)
            .then(if (tone == ChipTone.Neutral) Modifier.border(1.dp, c.outline, CircleShape) else Modifier)
            .padding(horizontal = 11.dp, vertical = 5.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        if (leading != null) Icon(leading, contentDescription = null, tint = fg, modifier = Modifier.size(13.dp))
        Text(text, color = fg, style = MaterialTheme.typography.labelMedium)
    }
}

@Composable
fun TwinkleCard(
    modifier: Modifier = Modifier,
    tint: Color? = null,
    borderColor: Color? = null,
    borderWidth: Dp = 1.dp,
    content: @Composable () -> Unit,
) {
    val c = MaterialTheme.colorScheme
    Box(
        modifier
            .clip(MaterialTheme.shapes.medium)
            .background(tint ?: c.surface)
            .border(borderWidth, borderColor ?: c.outline, MaterialTheme.shapes.medium),
    ) { content() }
}

/** Tinted inline notice; Warn shows a warning glyph, the other tones a plain text strip. */
@Composable
fun InfoBanner(text: String, tone: ChipTone, modifier: Modifier = Modifier) {
    val c = MaterialTheme.colorScheme
    val x = MaterialTheme.extras
    val (bg, fg) = when (tone) {
        ChipTone.Ok -> x.okSoft to x.ok
        ChipTone.Warn -> x.warnSoft to x.warn
        ChipTone.Accent -> c.primaryContainer to c.onPrimaryContainer
        ChipTone.Neutral -> c.background to c.onSurfaceVariant
    }
    Row(
        modifier.fillMaxWidth().clip(MaterialTheme.shapes.medium).background(bg).padding(12.dp),
        horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically,
    ) {
        if (tone == ChipTone.Warn) Icon(TwinkleIcons.Warning, contentDescription = null, tint = fg, modifier = Modifier.size(20.dp))
        Text(text, style = MaterialTheme.typography.bodySmall, color = fg)
    }
}

/**
 * Themed switch shared by Settings and PC options.
 * [label] names the switch for screen readers: the row's title, since the switch is tapped on its own.
 */
@Composable
fun TwinkleSwitch(checked: Boolean, label: String? = null, onChange: (Boolean) -> Unit) {
    val c = MaterialTheme.colorScheme
    Switch(
        checked = checked, onCheckedChange = onChange,
        modifier = if (label != null) Modifier.semantics { contentDescription = label } else Modifier,
        // Off: a solid grey thumb on the outline track, so it reads as "off" and not as "disabled".
        colors = SwitchDefaults.colors(checkedTrackColor = c.primary, checkedThumbColor = c.onPrimary, uncheckedTrackColor = c.surface, uncheckedThumbColor = c.onSurfaceVariant, uncheckedBorderColor = c.onSurfaceVariant),
    )
}

/**
 * Incoming-transfer prompt. Cannot be dismissed by tapping outside or pressing back:
 * the user must explicitly accept or decline so the sender gets a definite answer.
 */
@Composable
fun IncomingDialog(manifest: TransferManifest, onDecide: (accept: Boolean, trust: Boolean) -> Unit) {
    var trust by remember { mutableStateOf(false) }
    AlertDialog(
        onDismissRequest = {},
        properties = DialogProperties(dismissOnClickOutside = false, dismissOnBackPress = false),
        title = { Text(stringResource(R.string.incoming_title)) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text(stringResource(R.string.incoming_body, manifest.senderName, manifest.files.size, formatBytes(manifest.totalBytes)))
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Checkbox(checked = trust, onCheckedChange = { trust = it })
                    Text(stringResource(R.string.incoming_trust), style = MaterialTheme.typography.bodyMedium)
                }
            }
        },
        confirmButton = { TextButton(onClick = { onDecide(true, trust) }) { Text(stringResource(R.string.accept)) } },
        dismissButton = { TextButton(onClick = { onDecide(false, false) }) { Text(stringResource(R.string.decline)) } },
    )
}

/**
 * "X wants to connect": the first of the two pairing steps over BLE or Wi-Fi Aware. Nothing about the
 * network is released until the user taps Accept; the device name was cleaned of control and bidi characters.
 */
@Composable
fun ConnectRequestDialog(name: String, onDecide: (accept: Boolean, trust: Boolean) -> Unit) {
    var trust by remember { mutableStateOf(false) }
    AlertDialog(
        onDismissRequest = {},
        properties = DialogProperties(dismissOnClickOutside = false, dismissOnBackPress = false),
        title = { Text(stringResource(R.string.connect_request_title)) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text(stringResource(R.string.connect_request_body, name))
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Checkbox(checked = trust, onCheckedChange = { trust = it })
                    Text(stringResource(R.string.incoming_trust), style = MaterialTheme.typography.bodyMedium)
                }
            }
        },
        confirmButton = { TextButton(onClick = { onDecide(true, trust) }) { Text(stringResource(R.string.accept)) } },
        dismissButton = { TextButton(onClick = { onDecide(false, false) }) { Text(stringResource(R.string.decline)) } },
    )
}

/** Shows [ConnectRequestDialog] whenever the controller has a pending request; place it once on any screen that listens. */
@Composable
fun ConnectRequestHost() {
    val request by app.twinkle.TransferController.connectRequest.collectAsStateWithLifecycle()
    request?.let { r -> ConnectRequestDialog(r.name) { yes, trust -> app.twinkle.TransferController.answerConnect(yes, trust) } }
}

/** Installs a received .apk / .apks after the user taps it; the system shows its own confirmation. */
@Composable
fun InstallButton(item: app.twinkle.data.Installable, modifier: Modifier = Modifier) {
    val ctx = androidx.compose.ui.platform.LocalContext.current
    val scope = androidx.compose.runtime.rememberCoroutineScope()
    var busy by remember { mutableStateOf(false) }
    val needAllow = stringResource(R.string.install_allow_source)
    val failed = stringResource(R.string.install_failed_short)
    TwinkleButton(
        stringResource(R.string.install_app, item.name),
        onClick = {
            if (busy) return@TwinkleButton
            if (!app.twinkle.install.ApkInstaller.canInstall(ctx)) {
                android.widget.Toast.makeText(ctx, needAllow, android.widget.Toast.LENGTH_LONG).show()
                app.twinkle.install.ApkInstaller.openAllowSourceSettings(ctx)
                return@TwinkleButton
            }
            busy = true
            scope.launch {
                runCatching { kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) { app.twinkle.install.ApkInstaller.install(ctx, android.net.Uri.parse(item.uri), item.name) } }
                    .onFailure { e -> android.widget.Toast.makeText(ctx, failed + (e.message?.let { ": " + it } ?: ""), android.widget.Toast.LENGTH_LONG).show() }
                busy = false
            }
        },
        modifier = modifier, kind = ButtonKind.Tonal, height = 48, enabled = !busy,
    )
}

@Composable
fun IconBadge(icon: ImageVector, bg: Color, fg: Color, size: Int = 40) {
    Box(
        Modifier.size(size.dp).clip(RoundedCornerShape((size * 0.3).dp)).background(bg),
        contentAlignment = Alignment.Center,
    ) { Icon(icon, contentDescription = null, tint = fg, modifier = Modifier.size((size / 2).dp)) }
}

@Composable
fun ThickProgress(fraction: Float, modifier: Modifier = Modifier, color: Color = MaterialTheme.colorScheme.primary) {
    LinearProgressIndicator(
        progress = { fraction.coerceIn(0f, 1f) },
        modifier = modifier.fillMaxWidth().height(10.dp).clip(RoundedCornerShape(5.dp)),
        color = color,
        trackColor = MaterialTheme.colorScheme.primaryContainer,
        strokeCap = StrokeCap.Round,
        gapSize = 0.dp,
        drawStopIndicator = {},
    )
}

@Composable
fun ThinProgress(fraction: Float, modifier: Modifier = Modifier, color: Color = MaterialTheme.colorScheme.primary) {
    LinearProgressIndicator(
        progress = { fraction.coerceIn(0f, 1f) },
        modifier = modifier.fillMaxWidth().height(4.dp).clip(RoundedCornerShape(2.dp)),
        color = color,
        trackColor = MaterialTheme.colorScheme.primaryContainer,
        strokeCap = StrokeCap.Butt,
        gapSize = 0.dp,
        drawStopIndicator = {},
    )
}

/** Speed history drawn as an area sparkline, matching the Transfer artboard. */
@Composable
fun Sparkline(samples: List<Float>, modifier: Modifier = Modifier) {
    val color = MaterialTheme.colorScheme.primary
    Canvas(modifier.fillMaxWidth().height(56.dp)) {
        if (samples.size < 2) return@Canvas
        val max = (samples.maxOrNull() ?: 1f).coerceAtLeast(1f)
        val stepX = size.width / (samples.size - 1)
        val pts = samples.mapIndexed { i, v -> Offset(i * stepX, size.height - (v / max) * (size.height - 8f) - 4f) }
        val line = Path().apply {
            moveTo(pts.first().x, pts.first().y)
            pts.drop(1).forEach { lineTo(it.x, it.y) }
        }
        val area = Path().apply {
            addPath(line)
            lineTo(pts.last().x, size.height)
            lineTo(pts.first().x, size.height)
            close()
        }
        drawPath(area, Brush.verticalGradient(listOf(color.copy(alpha = 0.22f), color.copy(alpha = 0f))))
        drawPath(line, color, style = Stroke(width = 2.dp.toPx()))
        drawCircle(color, radius = 4.dp.toPx(), center = pts.last())
    }
}

@Composable
fun SectionLabel(text: String, trailing: String? = null) {
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.Bottom) {
        Text(text, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        if (trailing != null) Text(trailing, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@Composable
/**
 * One file in a transfer: icon, name and [trailing] (percent, size or status) on top, a bar, and for a file still
 * moving a line under the bar with [detailStart] (amount received of the total) and [detailEnd] (its time left).
 */
fun FileRow(
    name: String, trailing: String, fraction: Float, icon: ImageVector, done: Boolean, skipped: Boolean,
    detailStart: String? = null, detailEnd: String? = null,
) {
    val c = MaterialTheme.colorScheme
    val x = MaterialTheme.extras
    val badgeBg = when { skipped -> c.background; done -> x.okSoft; else -> c.primaryContainer }
    val badgeFg = when { skipped -> c.onSurfaceVariant; done -> x.ok; else -> c.primary }
    val barColor = when { skipped -> c.outline; done -> x.ok; else -> c.primary }
    TwinkleCard(Modifier.fillMaxWidth()) {
        Column(Modifier.padding(horizontal = 14.dp, vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                IconBadge(icon, badgeBg, badgeFg, size = 34)
                Text(
                    name, Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis,
                    style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.Medium,
                )
                Text(trailing, style = MaterialTheme.typography.bodySmall, color = if (skipped) x.warn else c.onSurfaceVariant)
            }
            ThinProgress(if (skipped || done) 1f else fraction, color = barColor)
            if (detailStart != null || detailEnd != null) {
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                    Text(detailStart.orEmpty(), style = MaterialTheme.typography.labelSmall, color = c.onSurfaceVariant, maxLines = 1)
                    Text(detailEnd.orEmpty(), style = MaterialTheme.typography.labelSmall, color = c.onSurfaceVariant, maxLines = 1)
                }
            }
        }
    }
}
