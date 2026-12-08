package app.twinkle.ui

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.twinkle.BuildConfig
import app.twinkle.R
import app.twinkle.update.AppUpdater
import app.twinkle.update.UpdateState

/**
 * Home-screen card shown when an update is waiting: the version, its notes (website build), and one button that
 * moves it along (update, then install). "Later" hides it until a newer version than this one appears.
 */
@Composable
fun UpdateBanner(modifier: Modifier = Modifier) {
    val ctx = LocalContext.current
    val c = MaterialTheme.colorScheme
    val state by AppUpdater.state.collectAsStateWithLifecycle()
    var hiddenFor by remember { mutableIntStateOf(app.twinkle.update.UpdatePrefs.dismissedVersion(ctx)) }
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.StartIntentSenderForResult()) { result ->
        if (result.resultCode != android.app.Activity.RESULT_OK) AppUpdater.onFlowDeclined()
    }
    val s = state
    if (s is UpdateState.Available && s.versionCode == hiddenFor) return
    if (s !is UpdateState.Available && s !is UpdateState.Downloading && s != UpdateState.Downloaded) return
    val lang = androidx.compose.ui.platform.LocalConfiguration.current.locales[0].language
    val notes = AppUpdater.available(lang)?.second

    TwinkleCard(modifier.fillMaxWidth()) {
        Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                IconBadge(TwinkleIcons.ArrowDown, c.primaryContainer, c.primary, size = 36)
                Column(Modifier.weight(1f)) {
                    Text(stringResource(R.string.upd_banner_title), style = MaterialTheme.typography.titleMedium)
                    val name = (s as? UpdateState.Available)?.versionName?.takeIf { it.isNotBlank() }
                    Text(
                        when (s) {
                            is UpdateState.Downloading -> stringResource(R.string.upd_downloading, s.percent)
                            UpdateState.Downloaded -> stringResource(R.string.upd_downloaded)
                            else -> name?.let { stringResource(R.string.upd_banner_version, it) } ?: stringResource(R.string.upd_available)
                        },
                        style = MaterialTheme.typography.bodySmall, color = c.onSurfaceVariant,
                    )
                }
            }
            if (s is UpdateState.Available && notes != null) {
                Text(notes, style = MaterialTheme.typography.bodySmall, color = c.onSurfaceVariant, maxLines = 4)
            }
            (s as? UpdateState.Downloading)?.let { LinearProgressIndicator(progress = { it.percent / 100f }, modifier = Modifier.fillMaxWidth()) }
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
                if (s is UpdateState.Available) {
                    TextButton(onClick = { AppUpdater.dismiss(ctx); hiddenFor = s.versionCode }) { Text(stringResource(R.string.upd_later), color = c.onSurfaceVariant) }
                    TextButton(onClick = { AppUpdater.start(ctx, launcher) }) { Text(stringResource(R.string.upd_update), color = c.primary) }
                }
                if (s == UpdateState.Downloaded) {
                    TextButton(onClick = { AppUpdater.install(ctx) }) { Text(stringResource(R.string.upd_install), color = c.primary) }
                }
            }
        }
    }
}

/**
 * Settings card for app updates (Google Play in the Play build, the website in the website build). "Check"
 * always looks; an update that already finished downloading is offered for install the moment the check sees it.
 */
@Composable
fun UpdateCard() {
    val ctx = LocalContext.current
    val c = MaterialTheme.colorScheme
    val state by AppUpdater.state.collectAsStateWithLifecycle()
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.StartIntentSenderForResult()) { result ->
        // RESULT_OK means Play accepted and is downloading (the listener reports progress); anything else is "no thanks".
        if (result.resultCode != android.app.Activity.RESULT_OK) AppUpdater.onFlowDeclined()
    }

    // A failed background check (offline at launch) is not the user's problem: show it, in red, only
    // after they tapped "Check" here themselves. Until then the card stays neutral.
    var userChecked by remember { mutableStateOf(false) }
    val shown = if (state == UpdateState.Failed && !userChecked) UpdateState.Idle else state

    TwinkleCard(Modifier.fillMaxWidth()) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                Column(Modifier.weight(1f)) {
                    Text(stringResource(R.string.upd_title), style = MaterialTheme.typography.bodyLarge)
                    Text(
                        when (val s = shown) {
                            UpdateState.Idle -> stringResource(R.string.upd_idle, BuildConfig.VERSION_NAME)
                            UpdateState.Checking -> stringResource(R.string.upd_checking)
                            UpdateState.UpToDate -> stringResource(R.string.upd_uptodate, BuildConfig.VERSION_NAME)
                            is UpdateState.Available -> stringResource(R.string.upd_available)
                            is UpdateState.Downloading -> stringResource(R.string.upd_downloading, s.percent)
                            UpdateState.Downloaded -> stringResource(R.string.upd_downloaded)
                            UpdateState.NotFromPlay -> stringResource(R.string.upd_not_play)
                            UpdateState.Failed -> stringResource(R.string.upd_failed)
                        },
                        style = MaterialTheme.typography.bodySmall, color = if (shown == UpdateState.Failed) c.error else c.onSurfaceVariant,
                    )
                }
                when (state) {
                    UpdateState.Idle, UpdateState.UpToDate, UpdateState.Failed, UpdateState.NotFromPlay ->
                        TextButton(onClick = { userChecked = true; AppUpdater.check(ctx) }) { Text(stringResource(R.string.upd_check), color = c.primary) }
                    is UpdateState.Available ->
                        TextButton(onClick = { AppUpdater.start(ctx, launcher) }) { Text(stringResource(R.string.upd_update), color = c.primary) }
                    UpdateState.Downloaded ->
                        TextButton(onClick = { AppUpdater.install(ctx) }) { Text(stringResource(R.string.upd_install), color = c.primary) }
                    else -> {}
                }
            }
            (state as? UpdateState.Downloading)?.let { LinearProgressIndicator(progress = { it.percent / 100f }, modifier = Modifier.fillMaxWidth()) }
        }
    }
}
