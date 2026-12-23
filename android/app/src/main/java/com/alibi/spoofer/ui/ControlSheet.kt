package com.alibi.spoofer.ui

import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.AutoAwesome
import androidx.compose.material.icons.rounded.Bookmark
import androidx.compose.material.icons.rounded.BookmarkAdd
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.DeleteOutline
import androidx.compose.material.icons.rounded.DeleteSweep
import androidx.compose.material.icons.rounded.ErrorOutline
import androidx.compose.material.icons.rounded.Explore
import androidx.compose.material.icons.rounded.Home
import androidx.compose.material.icons.rounded.Park
import androidx.compose.material.icons.rounded.ShoppingCart
import androidx.compose.material.icons.rounded.MyLocation
import androidx.compose.material.icons.rounded.Navigation
import androidx.compose.material.icons.rounded.Place
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.Route
import androidx.compose.material.icons.rounded.Speed
import androidx.compose.material.icons.rounded.SwapVert
import androidx.compose.material.icons.rounded.Stop
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.FilledTonalIconButton
import androidx.compose.material3.Icon
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilterChip
import androidx.compose.material3.FilterChipDefaults
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedIconButton
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Slider
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.alibi.spoofer.R
import com.alibi.spoofer.service.SpoofError
import com.alibi.spoofer.service.SpoofPhase
import com.alibi.spoofer.service.SpooferState
import com.alibi.spoofer.ui.theme.LiveGreen
import com.alibi.spoofer.util.CustomLocation
import com.alibi.spoofer.util.RouteMode
import com.alibi.spoofer.util.WanderStyle
import kotlin.math.ln
import kotlin.math.pow
import kotlin.math.roundToInt

/** Everything the sheet can ask the screen/ViewModel to do. */
class SheetActions(
    val onModeChange: (SpooferMode) -> Unit,
    val onStartSingle: () -> Unit,
    val onStartRoute: () -> Unit,
    val onStop: () -> Unit,
    val onUseMyLocation: () -> Unit,
    val onClearTarget: () -> Unit,
    val onClearRoute: () -> Unit,
    val onRetryRoute: () -> Unit,
    val onSavePlace: () -> Unit,
    val onPickPlace: (CustomLocation) -> Unit,
    val onDeletePlace: (CustomLocation) -> Unit,
    val onGrantPermission: () -> Unit,
    /** "About phone", where Build number turns Developer options on. */
    val onOpenAboutPhone: () -> Unit,
    val onOpenDeveloperOptions: () -> Unit,
    val onDismissError: () -> Unit,
    val onWaitClick: (Int) -> Unit,
    val onMoveStop: (Int, Int) -> Unit,
    val onRemoveStop: (Int) -> Unit,
    val onLegMode: (Int, RouteMode) -> Unit,
    val onLegSpeed: (Int, Double) -> Unit,
    val onGlobalSmart: (Boolean) -> Unit,
    val onReverseRoute: () -> Unit,
    val onStartWander: () -> Unit,
    val onWanderStyle: (WanderStyle) -> Unit,
    /** Radius in metres; `commit` is true when the slider is released. */
    val onWanderRadius: (Int, Boolean) -> Unit,
    val onClearWander: () -> Unit
)

// ------------------------------------------------------------------- header (always visible)

@Composable
fun SheetHeader(ui: UiState, spoofer: SpooferState, actions: SheetActions) {
    Column(Modifier.fillMaxWidth().padding(horizontal = 20.dp)) {
        // Drag handle
        Box(
            Modifier
                .align(Alignment.CenterHorizontally)
                .padding(top = 10.dp, bottom = 12.dp)
                .size(width = 36.dp, height = 4.dp)
                .background(MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.4f), CircleShape)
        )

        // Setup first: nothing works until it's done, so it sits where it's always visible.
        if (!ui.isSetupDone) {
            SetupCard(ui, actions)
            Spacer(Modifier.height(12.dp))
        }

        // The three modes live in the part of the sheet that never collapses,
        // so Route and Wander can be found without dragging the sheet up.
        ModeSwitcher(ui.mode, actions.onModeChange)
        Spacer(Modifier.height(14.dp))

        Row(verticalAlignment = Alignment.CenterVertically) {
            StatusIcon(ui, spoofer)
            Spacer(Modifier.width(14.dp))
            Column(Modifier.weight(1f)) {
                Text(
                    statusTitle(ui, spoofer),
                    style = MaterialTheme.typography.titleMedium,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
                Text(
                    statusSubtitle(ui, spoofer),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
            }
            Spacer(Modifier.width(12.dp))
            PrimaryAction(ui, spoofer, actions)
        }

        if (spoofer.isRunning && spoofer.isRouteMode) {
            Spacer(Modifier.height(12.dp))
            LinearProgressIndicator(
                progress = { spoofer.progress },
                modifier = Modifier.fillMaxWidth().height(6.dp),
                color = LiveGreen,
                strokeCap = androidx.compose.ui.graphics.StrokeCap.Round
            )
        }
        Spacer(Modifier.height(16.dp))
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ModeSwitcher(mode: SpooferMode, onModeChange: (SpooferMode) -> Unit) {
    val modes = listOf(
        Triple(SpooferMode.SINGLE, R.string.mode_teleport, Icons.Rounded.Place),
        Triple(SpooferMode.ROUTE, R.string.mode_route, Icons.Rounded.Route),
        Triple(SpooferMode.WANDER, R.string.mode_wander, Icons.Rounded.Explore)
    )
    SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
        modes.forEachIndexed { i, (m, label, icon) ->
            SegmentedButton(
                selected = mode == m,
                onClick = { onModeChange(m) },
                shape = SegmentedButtonDefaults.itemShape(i, modes.size),
                icon = { Icon(icon, null, Modifier.size(18.dp)) },
                label = { Text(stringResource(label), maxLines = 1, overflow = TextOverflow.Ellipsis) }
            )
        }
    }
}

/**
 * The three things Android needs, as a checklist that ticks itself off when you come back
 * from Settings. Only the next step shows its explanation and button.
 */
@Composable
private fun SetupCard(ui: UiState, actions: SheetActions) {
    val permissionDone = ui.hasLocationPermission
    val mockDone = ui.isMockAppSet
    val devDone = mockDone || ui.isDevOptionsOn
    val done = listOf(permissionDone, devDone, mockDone)
    val current = done.indexOfFirst { !it }

    Card(
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerHighest),
        shape = MaterialTheme.shapes.medium
    ) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    stringResource(R.string.setup_title),
                    style = MaterialTheme.typography.titleSmall,
                    modifier = Modifier.weight(1f)
                )
                Text(
                    stringResource(R.string.setup_progress, done.count { it }, done.size),
                    style = MaterialTheme.typography.labelMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
            SetupStep(
                number = 1,
                title = stringResource(R.string.setup_step_permission),
                description = stringResource(R.string.setup_step_permission_desc),
                done = permissionDone,
                active = current == 0,
                action = stringResource(R.string.action_allow),
                onAction = actions.onGrantPermission
            )
            SetupStep(
                number = 2,
                title = stringResource(R.string.setup_step_dev),
                description = stringResource(R.string.setup_step_dev_desc),
                done = devDone,
                active = current == 1,
                action = stringResource(R.string.action_open_about_phone),
                onAction = actions.onOpenAboutPhone
            )
            SetupStep(
                number = 3,
                title = stringResource(R.string.setup_step_mock),
                description = stringResource(R.string.setup_step_mock_desc),
                done = mockDone,
                active = current == 2,
                action = stringResource(R.string.open_developer_options),
                onAction = actions.onOpenDeveloperOptions
            )
        }
    }
}

@Composable
private fun SetupStep(
    number: Int,
    title: String,
    description: String,
    done: Boolean,
    active: Boolean,
    action: String,
    onAction: () -> Unit
) {
    Row(verticalAlignment = Alignment.Top) {
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .size(24.dp)
                .background(
                    when {
                        done -> LiveGreen
                        active -> MaterialTheme.colorScheme.primary
                        else -> MaterialTheme.colorScheme.outlineVariant
                    },
                    CircleShape
                )
        ) {
            if (done) {
                Icon(Icons.Rounded.Check, contentDescription = null, tint = Color.White, modifier = Modifier.size(16.dp))
            } else {
                Text(
                    number.toString(),
                    style = MaterialTheme.typography.labelMedium,
                    color = if (active) MaterialTheme.colorScheme.onPrimary else MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
        }
        Spacer(Modifier.width(12.dp))
        Column(Modifier.weight(1f)) {
            Text(
                title,
                style = MaterialTheme.typography.bodyMedium,
                color = if (done) MaterialTheme.colorScheme.onSurfaceVariant else MaterialTheme.colorScheme.onSurface
            )
            if (active) {
                Text(
                    description,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
                Spacer(Modifier.height(8.dp))
                FilledTonalButton(onClick = onAction) { Text(action) }
            }
        }
    }
}

@Composable
private fun StatusIcon(ui: UiState, spoofer: SpooferState) {
    val live = spoofer.isRunning
    val (icon, container, content) = when {
        live -> Triple(
            when {
                spoofer.isRouteMode -> Icons.Rounded.Navigation
                spoofer.isWanderMode -> Icons.Rounded.Explore
                else -> Icons.Rounded.Place
            },
            LiveGreen, Color.White
        )
        ui.mode == SpooferMode.WANDER -> Triple(
            Icons.Rounded.Explore, MaterialTheme.colorScheme.primaryContainer, MaterialTheme.colorScheme.onPrimaryContainer
        )
        ui.mode == SpooferMode.ROUTE -> Triple(
            Icons.Rounded.Route, MaterialTheme.colorScheme.primaryContainer, MaterialTheme.colorScheme.onPrimaryContainer
        )
        else -> Triple(
            Icons.Rounded.Place, MaterialTheme.colorScheme.primaryContainer, MaterialTheme.colorScheme.onPrimaryContainer
        )
    }
    Box(contentAlignment = Alignment.Center) {
        if (live) PulseRing()
        Surface(shape = CircleShape, color = container, modifier = Modifier.size(44.dp)) {
            Box(contentAlignment = Alignment.Center) {
                Icon(icon, contentDescription = null, tint = content)
            }
        }
    }
}

/** Soft pulsing halo behind the live status icon. Only composed while spoofing. */
@Composable
private fun PulseRing() {
    val pulse by rememberInfiniteTransition(label = "pulse").animateFloat(
        initialValue = 1f, targetValue = 0.35f,
        animationSpec = infiniteRepeatable(tween(900), RepeatMode.Reverse), label = "pulseAlpha"
    )
    Box(
        Modifier
            .size(52.dp)
            // Read in the draw phase so the animation doesn't recompose every frame.
            .graphicsLayer { alpha = pulse * 0.35f }
            .background(LiveGreen, CircleShape)
    )
}

@Composable
private fun statusTitle(ui: UiState, spoofer: SpooferState): String = when {
    spoofer.isRunning -> when (spoofer.phase) {
        SpoofPhase.PINNED -> stringResource(R.string.status_pinned)
        SpoofPhase.MOVING -> stringResource(R.string.status_moving, spoofer.speedKmH.toInt())
        SpoofPhase.WAITING -> stringResource(R.string.status_waiting)
        SpoofPhase.ARRIVED -> stringResource(R.string.status_arrived)
        SpoofPhase.WANDERING ->
            if (spoofer.isLingering) stringResource(R.string.status_lingering)
            else stringResource(R.string.status_wandering, spoofer.speedKmH.roundToInt())
        SpoofPhase.IDLE -> stringResource(R.string.status_ready)
    }
    ui.mode == SpooferMode.WANDER ->
        if (ui.wanderCenter != null) ui.wanderCenterLabel ?: stringResource(R.string.wander_area)
        else stringResource(R.string.wander_pick_area)
    ui.mode == SpooferMode.SINGLE ->
        if (ui.singleTarget != null) ui.singleTargetLabel ?: stringResource(R.string.status_point_selected)
        else stringResource(R.string.status_pick_location)
    ui.waypoints.size < 2 -> stringResource(R.string.status_plan_route)
    ui.isCalculatingRoute -> stringResource(R.string.status_calculating)
    ui.routeError -> stringResource(R.string.status_route_failed)
    else -> "${formatDistance(ui.route.distanceMeters)} · ${formatDuration(ui.route.durationSeconds)}"
}

@Composable
private fun statusSubtitle(ui: UiState, spoofer: SpooferState): String = when {
    spoofer.isRunning -> when (spoofer.phase) {
        SpoofPhase.PINNED -> spoofer.currentLocation?.let { formatCoords(it) } ?: ""
        SpoofPhase.MOVING -> stringResource(
            R.string.status_progress, (spoofer.progress * 100).toInt(), formatDuration(spoofer.secondsRemaining)
        )
        SpoofPhase.WAITING -> stringResource(R.string.status_wait_left, formatClock(spoofer.waitSecondsRemaining))
        SpoofPhase.ARRIVED -> stringResource(R.string.status_holding)
        SpoofPhase.WANDERING -> stringResource(
            R.string.status_wander_elapsed,
            spoofer.wanderZone?.style?.label().orEmpty(),
            formatClock(spoofer.elapsedSeconds)
        )
        SpoofPhase.IDLE -> ""
    }
    ui.mode == SpooferMode.WANDER ->
        if (ui.wanderCenter != null) stringResource(R.string.wander_summary, ui.wanderStyle.label(), ui.wanderRadiusM)
        else stringResource(R.string.status_pick_hint)
    ui.mode == SpooferMode.SINGLE ->
        ui.singleTarget?.let { formatCoords(it) } ?: stringResource(R.string.status_pick_hint)
    ui.waypoints.size < 2 -> pluralStringResource(R.plurals.status_route_hint, ui.waypoints.size, ui.waypoints.size)
    ui.isCalculatingRoute || ui.routeError -> pluralStringResource(R.plurals.stops_count, ui.waypoints.size, ui.waypoints.size)
    else -> pluralStringResource(R.plurals.stops_count, ui.waypoints.size, ui.waypoints.size) +
        if (ui.isSmartActive) " · " + stringResource(R.string.smart) else ""
}

@Composable
private fun PrimaryAction(ui: UiState, spoofer: SpooferState, actions: SheetActions) {
    val running = spoofer.isRunning
    // While pinned to a point, picking another point offers "Move here" next to Stop.
    val canMove = running && !spoofer.isRouteMode && !spoofer.isWanderMode && ui.mode == SpooferMode.SINGLE &&
        ui.singleTarget != null && ui.singleTarget != spoofer.currentLocation
    // Same for a different (or newly drawn) wander zone.
    val canWanderHere = running && ui.mode == SpooferMode.WANDER &&
        ui.wanderZone != null && ui.wanderZone != spoofer.wanderZone

    when {
        canWanderHere -> Row(verticalAlignment = Alignment.CenterVertically) {
            FilledTonalIconButton(onClick = actions.onStop) {
                Icon(Icons.Rounded.Stop, contentDescription = stringResource(R.string.stop))
            }
            Spacer(Modifier.width(4.dp))
            Button(onClick = actions.onStartWander) { Text(stringResource(R.string.wander_here)) }
        }
        canMove -> Row(verticalAlignment = Alignment.CenterVertically) {
            FilledTonalIconButton(onClick = actions.onStop) {
                Icon(Icons.Rounded.Stop, contentDescription = stringResource(R.string.stop))
            }
            Spacer(Modifier.width(4.dp))
            Button(onClick = actions.onStartSingle) { Text(stringResource(R.string.move_here)) }
        }
        running -> Button(
            onClick = actions.onStop,
            colors = ButtonDefaults.buttonColors(
                containerColor = MaterialTheme.colorScheme.error,
                contentColor = MaterialTheme.colorScheme.onError
            )
        ) {
            Icon(Icons.Rounded.Stop, null, Modifier.size(18.dp))
            Spacer(Modifier.width(6.dp))
            Text(stringResource(R.string.stop))
        }
        ui.mode == SpooferMode.WANDER -> Button(onClick = actions.onStartWander, enabled = ui.wanderCenter != null && ui.isSetupDone) {
            Icon(Icons.Rounded.PlayArrow, null, Modifier.size(18.dp))
            Spacer(Modifier.width(6.dp))
            Text(stringResource(R.string.start))
        }
        ui.mode == SpooferMode.SINGLE -> Button(onClick = actions.onStartSingle, enabled = ui.singleTarget != null && ui.isSetupDone) {
            Icon(Icons.Rounded.PlayArrow, null, Modifier.size(18.dp))
            Spacer(Modifier.width(6.dp))
            Text(stringResource(R.string.teleport))
        }
        ui.routeError && ui.waypoints.size >= 2 -> FilledTonalButton(onClick = actions.onRetryRoute) {
            Text(stringResource(R.string.retry))
        }
        else -> Button(onClick = actions.onStartRoute, enabled = ui.canStartRoute && ui.isSetupDone) {
            if (ui.isCalculatingRoute) {
                CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp, color = MaterialTheme.colorScheme.onPrimary)
            } else {
                Icon(Icons.Rounded.PlayArrow, null, Modifier.size(18.dp))
            }
            Spacer(Modifier.width(6.dp))
            Text(stringResource(R.string.start))
        }
    }
}

// ------------------------------------------------------------------- body (scrolls)

@Composable
fun SheetBody(ui: UiState, spoofer: SpooferState, actions: SheetActions) {
    Column(
        Modifier.fillMaxWidth().padding(horizontal = 20.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp)
    ) {
        spoofer.error?.let { error ->
            val notAllowed = error == SpoofError.MOCK_NOT_ALLOWED
            NoticeCard(
                icon = Icons.Rounded.ErrorOutline,
                title = stringResource(R.string.error_title),
                body = stringResource(
                    when (error) {
                        SpoofError.MOCK_NOT_ALLOWED -> R.string.error_mock_not_allowed
                        SpoofError.PROVIDER_FAILED -> R.string.error_provider
                        SpoofError.NO_ROUTE -> R.string.error_no_route
                    }
                ),
                // When there's a fix, offer it right there instead of just "Dismiss".
                action = stringResource(if (notAllowed) R.string.open_developer_options else R.string.dismiss),
                onAction = if (notAllowed) {
                    {
                        actions.onDismissError()
                        actions.onOpenDeveloperOptions()
                    }
                } else actions.onDismissError,
                secondaryAction = if (notAllowed) stringResource(R.string.dismiss) else null,
                onSecondaryAction = actions.onDismissError
            )
        }

        when (ui.mode) {
            SpooferMode.SINGLE -> SinglePanel(ui, actions)
            SpooferMode.ROUTE -> RoutePanel(ui, actions)
            SpooferMode.WANDER -> WanderPanel(ui, actions)
        }

        SavedPlaces(ui.savedPlaces, actions)
    }
}

/** "Use my location", plus save and clear once a point is picked. */
@Composable
private fun PointActions(
    hasPoint: Boolean,
    actions: SheetActions,
    onClear: () -> Unit
) {
    Row(
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier.fillMaxWidth()
    ) {
        OutlinedButton(onClick = actions.onUseMyLocation, modifier = Modifier.weight(1f)) {
            Icon(Icons.Rounded.MyLocation, null, Modifier.size(18.dp))
            Spacer(Modifier.width(6.dp))
            Text(stringResource(R.string.use_my_location), maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        if (hasPoint) {
            OutlinedIconButton(onClick = actions.onSavePlace) {
                Icon(Icons.Rounded.BookmarkAdd, contentDescription = stringResource(R.string.save_this_place))
            }
            OutlinedIconButton(onClick = onClear) {
                Icon(Icons.Rounded.Close, contentDescription = stringResource(R.string.clear))
            }
        }
    }
}

@Composable
private fun SinglePanel(ui: UiState, actions: SheetActions) {
    PointActions(hasPoint = ui.singleTarget != null, actions = actions, onClear = actions.onClearTarget)
}

@Composable
private fun RoutePanel(ui: UiState, actions: SheetActions) {
    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        if (ui.waypoints.isEmpty()) {
            Text(
                stringResource(R.string.route_empty_hint),
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        } else {
            RouteEditor(
                waypoints = ui.waypoints,
                smart = ui.isGlobalSmart,
                onWaitClick = actions.onWaitClick,
                onMove = actions.onMoveStop,
                onRemove = actions.onRemoveStop,
                onLegMode = actions.onLegMode,
                onLegSpeed = actions.onLegSpeed
            )
        }

        if (ui.waypoints.size >= 2) PaceSelector(ui.isGlobalSmart, actions.onGlobalSmart)

        Row(
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier.fillMaxWidth()
        ) {
            OutlinedButton(onClick = actions.onUseMyLocation, modifier = Modifier.weight(1f)) {
                Icon(Icons.Rounded.MyLocation, null, Modifier.size(18.dp))
                Spacer(Modifier.width(6.dp))
                Text(stringResource(R.string.start_from_my_location), maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            if (ui.waypoints.size >= 2) {
                OutlinedIconButton(onClick = actions.onReverseRoute) {
                    Icon(Icons.Rounded.SwapVert, contentDescription = stringResource(R.string.reverse_route))
                }
            }
            if (ui.waypoints.isNotEmpty()) {
                OutlinedIconButton(onClick = actions.onClearRoute) {
                    Icon(Icons.Rounded.DeleteSweep, contentDescription = stringResource(R.string.clear_route))
                }
            }
        }
    }
}

/**
 * One choice for the whole route: realistic speeds that follow the road, or a fixed
 * speed per leg. Replaces the old route-wide switch, per-leg switches and settings default.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun PaceSelector(smart: Boolean, onChange: (Boolean) -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Text(stringResource(R.string.pace_title), style = MaterialTheme.typography.labelLarge)
        SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
            SegmentedButton(
                selected = smart,
                onClick = { onChange(true) },
                shape = SegmentedButtonDefaults.itemShape(0, 2),
                icon = { Icon(Icons.Rounded.AutoAwesome, null, Modifier.size(18.dp)) },
                label = { Text(stringResource(R.string.pace_realistic), maxLines = 1, overflow = TextOverflow.Ellipsis) }
            )
            SegmentedButton(
                selected = !smart,
                onClick = { onChange(false) },
                shape = SegmentedButtonDefaults.itemShape(1, 2),
                icon = { Icon(Icons.Rounded.Speed, null, Modifier.size(18.dp)) },
                label = { Text(stringResource(R.string.pace_fixed), maxLines = 1, overflow = TextOverflow.Ellipsis) }
            )
        }
        Text(
            stringResource(if (smart) R.string.pace_realistic_desc else R.string.pace_fixed_desc),
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant
        )
    }
}

@Composable
private fun WanderPanel(ui: UiState, actions: SheetActions) {
    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        if (ui.wanderCenter == null) {
            Text(
                stringResource(R.string.wander_pick_hint),
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        }

        Card(
            colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerHighest),
            shape = MaterialTheme.shapes.medium
        ) {
            Column(Modifier.padding(horizontal = 16.dp, vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Row(
                    Modifier.horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    WanderStyle.entries.forEach { style ->
                        FilterChip(
                            selected = ui.wanderStyle == style,
                            onClick = { actions.onWanderStyle(style) },
                            label = { Text(style.label()) },
                            leadingIcon = { Icon(style.icon(), null, Modifier.size(FilterChipDefaults.IconSize)) }
                        )
                    }
                }
                Text(
                    stringResource(
                        when (ui.wanderStyle) {
                            WanderStyle.HOME -> R.string.wander_desc_home
                            WanderStyle.STORE -> R.string.wander_desc_store
                            WanderStyle.OUTDOORS -> R.string.wander_desc_outdoors
                        }
                    ),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )

                Spacer(Modifier.height(4.dp))
                RadiusSlider(ui.wanderRadiusM, actions.onWanderRadius)
            }
        }

        PointActions(hasPoint = ui.wanderCenter != null, actions = actions, onClear = actions.onClearWander)
    }
}

/**
 * Radius from 5 m to 500 m on a log scale, so small rooms are as easy to set as a park.
 * Updates the map live while dragging; saved on release.
 */
@Composable
private fun RadiusSlider(radiusM: Int, onChange: (Int, Boolean) -> Unit) {
    val min = WanderStyle.MIN_RADIUS_M.toDouble()
    val max = WanderStyle.MAX_RADIUS_M.toDouble()
    fun toPos(r: Int) = (ln(r / min) / ln(max / min)).toFloat().coerceIn(0f, 1f)
    fun toRadius(p: Float): Int {
        val raw = min * (max / min).pow(p.toDouble())
        // Friendly steps: 1 m under 30 m, 5 m under 100 m, then 10 m.
        val step = when {
            raw < 30 -> 1
            raw < 100 -> 5
            else -> 10
        }
        return ((raw / step).roundToInt() * step).coerceIn(min.toInt(), max.toInt())
    }

    var pos by remember { mutableFloatStateOf(toPos(radiusM)) }
    // Follow outside changes (e.g. picking a style resets the size) without fighting an ongoing drag.
    LaunchedEffect(radiusM) {
        if (toRadius(pos) != radiusM) pos = toPos(radiusM)
    }
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text(
            stringResource(R.string.wander_area_size),
            style = MaterialTheme.typography.labelLarge,
            modifier = Modifier.weight(1f)
        )
        Text(
            stringResource(R.string.wander_radius_value, toRadius(pos)),
            style = MaterialTheme.typography.labelLarge,
            color = MaterialTheme.colorScheme.primary
        )
    }
    Slider(
        value = pos,
        onValueChange = {
            pos = it
            onChange(toRadius(it), false)
        },
        onValueChangeFinished = { onChange(toRadius(pos), true) }
    )
}

@Composable
fun WanderStyle.label(): String = stringResource(
    when (this) {
        WanderStyle.HOME -> R.string.wander_style_home
        WanderStyle.STORE -> R.string.wander_style_store
        WanderStyle.OUTDOORS -> R.string.wander_style_outdoors
    }
)

private fun WanderStyle.icon(): ImageVector = when (this) {
    WanderStyle.HOME -> Icons.Rounded.Home
    WanderStyle.STORE -> Icons.Rounded.ShoppingCart
    WanderStyle.OUTDOORS -> Icons.Rounded.Park
}

@Composable
private fun SavedPlaces(places: List<CustomLocation>, actions: SheetActions) {
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Rounded.Bookmark, null, Modifier.size(18.dp), tint = MaterialTheme.colorScheme.primary)
            Spacer(Modifier.width(8.dp))
            Text(stringResource(R.string.saved_places), style = MaterialTheme.typography.titleSmall, modifier = Modifier.weight(1f))
            TextButton(onClick = actions.onSavePlace) {
                Icon(Icons.Rounded.BookmarkAdd, null, Modifier.size(18.dp))
                Spacer(Modifier.width(4.dp))
                Text(stringResource(R.string.add_place))
            }
        }
        if (places.isEmpty()) {
            Text(
                stringResource(R.string.saved_places_empty),
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        } else {
            Row(
                Modifier.horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                places.forEach { place ->
                    PlaceChip(place, onPick = { actions.onPickPlace(place) }, onDelete = { actions.onDeletePlace(place) })
                }
            }
            Text(
                stringResource(R.string.saved_places_hint),
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        }
    }
}

/**
 * Tap to use, long-press to delete. The old tiny "×" sat right next to the label,
 * so reaching for a place could delete it instead.
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun PlaceChip(place: CustomLocation, onPick: () -> Unit, onDelete: () -> Unit) {
    var menuOpen by remember { mutableStateOf(false) }
    val deleteLabel = stringResource(R.string.cd_delete_place, place.name)
    Box {
        Surface(
            shape = MaterialTheme.shapes.small,
            color = MaterialTheme.colorScheme.surfaceContainerHighest,
            border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant)
        ) {
            Text(
                "${place.emoji} ${place.name}",
                style = MaterialTheme.typography.labelLarge,
                maxLines = 1,
                modifier = Modifier
                    .combinedClickable(
                        onClick = onPick,
                        onLongClick = { menuOpen = true },
                        onLongClickLabel = deleteLabel
                    )
                    .padding(horizontal = 12.dp, vertical = 8.dp)
            )
        }
        DropdownMenu(expanded = menuOpen, onDismissRequest = { menuOpen = false }) {
            DropdownMenuItem(
                text = { Text(deleteLabel) },
                leadingIcon = { Icon(Icons.Rounded.DeleteOutline, null) },
                onClick = {
                    menuOpen = false
                    onDelete()
                }
            )
        }
    }
}

@Composable
private fun NoticeCard(
    icon: ImageVector,
    title: String,
    body: String,
    action: String,
    onAction: () -> Unit,
    secondaryAction: String? = null,
    onSecondaryAction: () -> Unit = {}
) {
    Card(
        colors = CardDefaults.cardColors(
            containerColor = MaterialTheme.colorScheme.errorContainer,
            contentColor = MaterialTheme.colorScheme.onErrorContainer
        ),
        shape = MaterialTheme.shapes.medium
    ) {
        Column(Modifier.padding(16.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(icon, null)
                Spacer(Modifier.width(12.dp))
                Text(title, style = MaterialTheme.typography.titleSmall)
            }
            Spacer(Modifier.height(6.dp))
            Text(body, style = MaterialTheme.typography.bodyMedium)
            Row(Modifier.align(Alignment.End)) {
                if (secondaryAction != null) TextButton(onClick = onSecondaryAction) { Text(secondaryAction) }
                TextButton(onClick = onAction) { Text(action) }
            }
        }
    }
}
