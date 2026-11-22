package com.publikhq.ghost

import android.provider.Settings
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.systemBars
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.TextAutoSize
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay

/** One setup step: the animation, the title, where to go, and a button to Settings. */
@Composable
fun SetupScreen(step: SetupStep, onOpenSettings: () -> Unit) {
    val palette = LocalPalette.current
    Column(
        Modifier
            .fillMaxSize()
            .background(palette.background)
            .windowInsetsPadding(WindowInsets.systemBars)
            .padding(horizontal = 24.dp)
            .padding(bottom = 12.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Spacer(Modifier.weight(1f))
        SettingsGuide(step.pages)
        Spacer(Modifier.weight(1f))
        Text(
            step.title, fontSize = 28.sp, fontWeight = FontWeight.Bold, color = palette.primary,
            textAlign = TextAlign.Center,
        )
        Spacer(Modifier.height(10.dp))
        PathLine(step.path)
        step.hint?.let {
            Spacer(Modifier.height(10.dp))
            Text(it, fontSize = 15.sp, color = palette.secondary, textAlign = TextAlign.Center)
        }
        Spacer(Modifier.height(28.dp))
        GhostButton("Open Settings", onOpenSettings, Modifier.fillMaxWidth())
    }
}

/** "Settings › About phone › Build number". The line gets smaller to fit, to 70 percent, as on iPhone. */
@Composable
private fun PathLine(path: List<String>) {
    val palette = LocalPalette.current
    val line = buildAnnotatedString {
        path.forEachIndexed { index, name ->
            if (index > 0) withStyle(SpanStyle(color = palette.tertiary, fontWeight = FontWeight.Bold)) { append("  ›  ") }
            val last = index == path.lastIndex
            withStyle(
                SpanStyle(
                    color = if (last) palette.primary else palette.secondary,
                    fontWeight = if (last) FontWeight.SemiBold else FontWeight.Normal,
                ),
            ) { append(name) }
        }
    }
    Text(
        line, maxLines = 1, textAlign = TextAlign.Center,
        autoSize = TextAutoSize.StepBased(minFontSize = 10.5.sp, maxFontSize = 15.sp, stepSize = 0.5.sp),
        modifier = Modifier.fillMaxWidth().semantics { contentDescription = path.joinToString(", then ") },
    )
}

/** A small drawing of the Settings app that taps through [pages] in a loop. */
@Composable
private fun SettingsGuide(pages: List<GuidePage>) {
    val palette = LocalPalette.current
    val context = LocalContext.current
    // With animations off in Android, show the last screen in its final state and do not move.
    val still = remember {
        Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f
    }
    var index by remember(pages) { mutableIntStateOf(if (still) pages.lastIndex else 0) }
    var pressed by remember(pages) { mutableStateOf(false) }
    var done by remember(pages) { mutableStateOf(still) }

    LaunchedEffect(pages, still) {
        if (still) return@LaunchedEffect
        while (true) {
            for (next in pages.indices) {
                index = next
                done = false
                delay(900)
                val action = pages[next].action
                if (action is GuidePage.Action.Taps) {
                    repeat(action.count) {
                        pressed = true
                        delay(140)
                        pressed = false
                        delay(140)
                    }
                    delay(300)
                    continue
                }
                pressed = true
                delay(350)
                if (action != GuidePage.Action.Open) done = true
                pressed = false
                delay(if (action == GuidePage.Action.Open) 300 else 1800)
            }
        }
    }

    val shape = RoundedCornerShape(34.dp)
    Box(
        Modifier
            .widthIn(max = 300.dp)
            .fillMaxWidth()
            .height(300.dp)
            .shadow(24.dp, shape, ambientColor = Color.Black.copy(alpha = 0.25f), spotColor = Color.Black.copy(alpha = 0.25f))
            .clip(shape)
            .background(palette.card)
            .border(1.dp, palette.primary.copy(alpha = 0.08f), shape)
            .clearAndSetSemantics {},
    ) {
        AnimatedContent(
            targetState = index,
            transitionSpec = {
                (slideInHorizontally(tween(450)) { it } + fadeIn(tween(450))) togetherWith
                    (slideOutHorizontally(tween(450)) { -it } + fadeOut(tween(450)))
            },
            label = "page",
        ) { shown ->
            // Only the page that is on its way in shows the press and the result.
            val live = shown == index
            GuideScreen(pages[shown], pressed && live, done && live)
        }
    }
}

@Composable
private fun GuideScreen(page: GuidePage, pressed: Boolean, done: Boolean) {
    val palette = LocalPalette.current
    Column(Modifier.fillMaxSize().padding(horizontal = 18.dp)) {
        Text(
            page.title, fontWeight = FontWeight.Bold, color = palette.primary,
            autoSize = TextAutoSize.StepBased(minFontSize = 16.sp, maxFontSize = 22.sp, stepSize = 0.5.sp),
            modifier = Modifier.padding(top = 26.dp, start = 6.dp, end = 6.dp).fillMaxWidth().height(30.dp), maxLines = 1,
        )
        Spacer(Modifier.height(14.dp))
        Column(Modifier.clip(RoundedCornerShape(16.dp)).background(palette.rows)) {
            Placeholder(96)
            GuideDivider()
            TargetRow(page, pressed, done)
            GuideDivider()
            Placeholder(132)
            GuideDivider()
            Placeholder(74)
        }
    }
}

@Composable
private fun GuideDivider() {
    val palette = LocalPalette.current
    Box(Modifier.padding(start = 52.dp).fillMaxWidth().height(1.dp).background(palette.primary.copy(alpha = 0.07f)))
}

@Composable
private fun Placeholder(width: Int) {
    val gray = LocalPalette.current.primary.copy(alpha = 0.08f)
    Row(
        Modifier.fillMaxWidth().height(46.dp).padding(horizontal = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Box(Modifier.size(28.dp).clip(RoundedCornerShape(7.dp)).background(gray))
        Box(Modifier.width(width.dp).height(10.dp).clip(CircleShape).background(gray))
    }
}

@Composable
private fun TargetRow(page: GuidePage, pressed: Boolean, done: Boolean) {
    val palette = LocalPalette.current
    val speed = if (page.action is GuidePage.Action.Taps) 110 else 250
    val highlight by animateFloatAsState(if (pressed) 0.16f else 0f, tween(speed), label = "highlight")
    val touchScale by animateFloatAsState(if (pressed) 0.8f else 1.5f, tween(speed), label = "touchScale")
    val touchAlpha by animateFloatAsState(if (pressed) 1f else 0f, tween(speed), label = "touchAlpha")
    Box(Modifier.fillMaxWidth().height(50.dp).background(palette.blue.copy(alpha = highlight))) {
        Row(
            Modifier.fillMaxSize().padding(horizontal = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Box(
                Modifier.size(28.dp).clip(RoundedCornerShape(7.dp)).background(if (page.blueTint) palette.blue else Color(0xFF8E8E93)),
                contentAlignment = Alignment.Center,
            ) {
                val symbol = when (page.symbol) {
                    GuidePage.Symbol.Gear -> R.drawable.ic_gear
                    GuidePage.Symbol.Info -> R.drawable.ic_info
                    GuidePage.Symbol.Tools -> R.drawable.ic_tools
                    GuidePage.Symbol.Pin -> R.drawable.ic_pin
                }
                Icon(painterResource(symbol), null, Modifier.size(16.dp), tint = Color.White)
            }
            Text(
                page.row, fontWeight = FontWeight.Medium, color = palette.primary, maxLines = 1,
                autoSize = TextAutoSize.StepBased(minFontSize = 13.6.sp, maxFontSize = 17.sp, stepSize = 0.2.sp),
                modifier = Modifier.weight(1f),
            )
            Trailing(page.action, done)
        }
        // The finger: a soft dot that presses the row.
        Box(
            Modifier
                .align(Alignment.CenterEnd)
                .padding(end = 22.dp)
                .size(34.dp)
                .scale(touchScale)
                .alpha(touchAlpha)
                .clip(CircleShape)
                .background(palette.blue.copy(alpha = 0.35f))
                .border(1.5.dp, palette.blue.copy(alpha = 0.7f), CircleShape),
        )
    }
}

@Composable
private fun Trailing(action: GuidePage.Action, done: Boolean) {
    val palette = LocalPalette.current
    when (action) {
        GuidePage.Action.Open ->
            Icon(painterResource(R.drawable.ic_chevron), null, Modifier.size(18.dp), tint = palette.tertiary)
        GuidePage.Action.Toggle -> {
            val knob by animateDpAsState(if (done) 18.dp else 0.dp, tween(300), label = "knob")
            Box(
                Modifier.size(width = 46.dp, height = 28.dp).clip(CircleShape)
                    .background(if (done) palette.green else palette.primary.copy(alpha = 0.16f)).padding(2.dp),
            ) {
                Box(Modifier.offset(x = knob).size(24.dp).clip(CircleShape).background(Color.White))
            }
        }
        is GuidePage.Action.Taps -> Unit
        GuidePage.Action.Choose -> {
            val fill by animateFloatAsState(if (done) 1f else 0f, tween(300), label = "choose")
            Box(
                Modifier.size(24.dp).clip(CircleShape)
                    .background(palette.green.copy(alpha = fill))
                    .border(2.dp, if (done) palette.green else palette.tertiary, CircleShape),
                contentAlignment = Alignment.Center,
            ) {
                Box(Modifier.size(9.dp).alpha(fill).clip(CircleShape).background(Color.White))
            }
        }
    }
}
