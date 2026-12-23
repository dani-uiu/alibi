package com.alibi.spoofer.util

import android.content.Context
import android.content.SharedPreferences
import androidx.core.content.edit
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

enum class ThemeMode { SYSTEM, LIGHT, DARK }

data class AppSettings(
    val themeMode: ThemeMode = ThemeMode.SYSTEM,
    /** Wallpaper-based Material You colours (Android 12+). */
    val dynamicColor: Boolean = false,
    /** Darken map tiles when the app is in dark theme. */
    val darkMap: Boolean = true,
    /** Last pace picked for routes: realistic (Smart) or a fixed speed. Realistic until changed. */
    val smartPace: Boolean = true,
    /** Add realistic GPS noise (jitter, drifting accuracy) to simulated fixes. */
    val gpsNoise: Boolean = true,
    /** Last wander setup, so it's ready next time. */
    val wanderStyle: WanderStyle = WanderStyle.HOME,
    val wanderRadiusM: Int = WanderStyle.HOME.defaultRadiusM
)

/** App preferences, shared by the UI and the location service in the same process. */
object SettingsRepository {

    private const val PREFS_NAME = "app_settings"

    private var prefs: SharedPreferences? = null
    private val _settings = MutableStateFlow(AppSettings())
    val settings: StateFlow<AppSettings> = _settings.asStateFlow()

    /** Safe to call repeatedly; loads once. */
    @Synchronized
    fun init(context: Context) {
        if (prefs != null) return
        val p = context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        prefs = p
        val d = AppSettings()
        _settings.value = AppSettings(
            themeMode = enumOr(p.getString("theme", null), d.themeMode),
            dynamicColor = p.getBoolean("dynamic_color", d.dynamicColor),
            darkMap = p.getBoolean("dark_map", d.darkMap),
            smartPace = p.getBoolean("smart_pace", d.smartPace),
            gpsNoise = p.getBoolean("gps_noise", d.gpsNoise),
            wanderStyle = enumOr(p.getString("wander_style", null), d.wanderStyle),
            wanderRadiusM = p.getInt("wander_radius", d.wanderRadiusM)
                .coerceIn(WanderStyle.MIN_RADIUS_M, WanderStyle.MAX_RADIUS_M)
        )
    }

    fun update(transform: (AppSettings) -> AppSettings) {
        val next = transform(_settings.value)
        if (next == _settings.value) return
        _settings.value = next
        prefs?.edit {
            putString("theme", next.themeMode.name)
            putBoolean("dynamic_color", next.dynamicColor)
            putBoolean("dark_map", next.darkMap)
            putBoolean("smart_pace", next.smartPace)
            putBoolean("gps_noise", next.gpsNoise)
            putString("wander_style", next.wanderStyle.name)
            putInt("wander_radius", next.wanderRadiusM)
        }
    }

    private inline fun <reified E : Enum<E>> enumOr(name: String?, default: E): E =
        enumValues<E>().firstOrNull { it.name == name } ?: default
}
