package com.publikhq.ghost

/** One Settings screen in the animation: its title and the one row to tap. */
data class GuidePage(
    val title: String,
    val symbol: Symbol,
    val blueTint: Boolean,
    val row: String,
    val action: Action = Action.Open,
) {
    enum class Symbol { Gear, Info, Tools, Pin }

    /** The actions have no text of their own: every word in the guide is the name of an Android setting. */
    sealed interface Action {
        data object Open : Action
        data object Toggle : Action

        /** The finger taps the row [count] times. */
        data class Taps(val count: Int) : Action

        /** A round mark that fills when the row is selected. */
        data object Choose : Action
    }
}

/**
 * What the phone needs before the app can work. The app shows nothing else
 * until each step is complete. The app reads both from Android; the person
 * confirms nothing.
 */
enum class SetupStep {
    DeveloperOptions,
    MockApp;

    val title: String
        get() = when (this) {
            DeveloperOptions -> "Turn on Developer options"
            MockApp -> "Select the mock location app"
        }

    /** Where to go in the Settings app. */
    val path: List<String>
        get() = when (this) {
            DeveloperOptions -> listOf("Settings", "About phone", "Build number")
            MockApp -> listOf("Settings", "Developer options", "Select mock location app")
        }

    /** What to do at the end of the path. The same line as the pairing step of the iPhone app. */
    val hint: String?
        get() = when (this) {
            DeveloperOptions -> null
            MockApp -> "Tap $APP_NAME there."
        }

    /** The Settings screens the animation shows, in order. */
    val pages: List<GuidePage>
        get() = when (this) {
            DeveloperOptions -> listOf(
                GuidePage("Settings", GuidePage.Symbol.Info, false, "About phone"),
                GuidePage("About phone", GuidePage.Symbol.Tools, false, "Build number", GuidePage.Action.Taps(7)),
                GuidePage("Developer options", GuidePage.Symbol.Tools, false, "Use developer options", GuidePage.Action.Toggle),
            )
            MockApp -> listOf(
                GuidePage("Settings", GuidePage.Symbol.Tools, false, "Developer options"),
                GuidePage("Developer options", GuidePage.Symbol.Pin, true, "Select mock location app"),
                GuidePage("Select mock location app", GuidePage.Symbol.Pin, true, APP_NAME, GuidePage.Action.Choose),
            )
        }

    companion object {
        const val APP_NAME = "publik ghost"

        /** The location permission is not a setup step: Connect asks for it. */
        fun of(blocker: Blocker?): SetupStep? = when (blocker) {
            Blocker.DeveloperOptions -> DeveloperOptions
            Blocker.MockApp -> MockApp
            Blocker.LocationPermission, null -> null
        }
    }
}
