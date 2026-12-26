package jp.tekewo.conversation

import android.graphics.Bitmap
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp
import kotlin.math.PI
import kotlin.math.sin

private val amber = Color(0xffffd8a6)

internal fun Modifier.dialogueBackground() = drawWithCache {
    val base = Brush.verticalGradient(listOf(Color(0xff253a3b), Color(0xff142f31), Color(0xff0c2023)))
    val glow = Brush.radialGradient(listOf(Color(0x995e402a), Color.Transparent),
        center = Offset(size.width * .5f, size.height * .27f), radius = size.maxDimension * .42f)
    onDrawBehind { drawRect(base); drawRect(glow) }
}

@Composable
internal fun DialogueStage(
    name: String, portrait: Bitmap?, profile: Runnable?, pending: Boolean, turn: Long?,
    fontSize: TextUnit, emotion: String, onChat: () -> Unit, content: @Composable ColumnScope.() -> Unit
) {
    val scroll = rememberScrollState()
    LaunchedEffect(turn) { scroll.scrollTo(0) }
    // Read the animation only during drawing. No timer runs when the reply is complete.
    val phase = if (pending) rememberInfiniteTransition(label = "reply").animateFloat(
        0f, (2 * PI).toFloat(), infiniteRepeatable(tween(1500, easing = LinearEasing)), label = "pulse")
    else null
    BoxWithConstraints(Modifier.fillMaxSize()) {
        // Reserve more room for larger text without moving the portrait as a reply streams in.
        val density = LocalDensity.current
        val textScale = with(density) { (16.dp / fontSize.toDp()).coerceIn(.65f, 1f) }
        val diameter = minOf(maxWidth * .8f, maxHeight * .42f, 344.dp) * textScale
        val compact = maxHeight < 260.dp
        Column(Modifier.fillMaxSize().verticalScroll(scroll).padding(bottom = 16.dp),
            horizontalAlignment = Alignment.CenterHorizontally) {
            if (!compact) {
                Spacer(Modifier.height((this@BoxWithConstraints.maxHeight * .025f).coerceAtMost(20.dp)))
                Box(Modifier.size(diameter)
                    .pointerInput(Unit) {
                        var distance = 0f
                        detectVerticalDragGestures(onDragStart = { distance = 0f },
                            onDragEnd = { if (distance < -55.dp.toPx()) onChat() }
                        ) { _, delta -> distance += delta }
                    }, contentAlignment = Alignment.Center) {
                    Canvas(Modifier.matchParentSize()) {
                        val r = size.minDimension / 2
                        val pulse = phase?.let { .5f + .5f * sin(it.value) } ?: 0f
                        drawCircle(Brush.radialGradient(
                            listOf(Color.Transparent, amber.copy(alpha = .11f + .11f * pulse), Color.Transparent),
                            radius = r * 1.1f), r * 1.1f)
                        drawCircle(amber.copy(alpha = .28f), r * (.96f + .04f * pulse), style = Stroke(1.dp.toPx()))
                        drawCircle(amber.copy(alpha = .76f), r * .905f, style = Stroke(1.5.dp.toPx()))
                    }
                    Box(Modifier.fillMaxSize(.90f).clip(CircleShape)
                        .background(Brush.linearGradient(listOf(Color(0xff51716a), Color(0xff203d3c))))
                        .then(if (name.isBlank()) Modifier else Modifier
                            .clickable(enabled = profile != null, role = Role.Button) { profile?.run() }
                            .semantics { contentDescription = "${name}のプロフィールを見る" }),
                        contentAlignment = Alignment.Center) {
                        when {
                            portrait != null -> Image(remember(portrait) { portrait.asImageBitmap() }, null,
                                Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
                            name.isNotBlank() -> Text(name.substring(0, name.offsetByCodePoints(0, 1)),
                                Modifier.clearAndSetSemantics { },
                                fontSize = with(density) { (diameter * .28f).toSp() }, color = amber)
                            else -> Icon(ConversationIcons.Person, null, Modifier.fillMaxSize(.4f), tint = amber)
                        }
                    }
                }
                if (phase != null) Canvas(Modifier.width(diameter * .56f).height(28.dp)) {
                    val time = phase.value
                    for (i in 0..32) {
                        val envelope = sin(PI * i / 32).toFloat()
                        val wave = .26f + .74f * sin(i * 2.1f + time * 2).let { it * it }
                        val h = envelope * wave * size.height * .42f
                        val x = i * size.width / 32
                        drawLine(amber.copy(alpha = .38f + envelope * .62f),
                            Offset(x, center.y - h), Offset(x, center.y + h), 2.6.dp.toPx(), StrokeCap.Round)
                    }
                }
            }
            Column(Modifier.fillMaxWidth().padding(horizontal = 24.dp, vertical = 16.dp),
                horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(16.dp)) {
                if (emotion.isNotBlank()) Text(emotion, color = amber, style = MaterialTheme.typography.bodyMedium,
                    textAlign = TextAlign.Center)
                content()
            }
        }
    }
}
