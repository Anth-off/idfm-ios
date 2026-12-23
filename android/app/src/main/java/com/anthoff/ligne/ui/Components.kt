package com.anthoff.ligne.ui

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.DirectionsWalk
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material.icons.rounded.ChevronRight
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.WarningAmber
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.anthoff.ligne.core.Journey
import com.anthoff.ligne.core.Leg
import com.anthoff.ligne.core.LigneFormat
import com.anthoff.ligne.core.LineInfo
import com.anthoff.ligne.core.TransitMode

/** Petit libellé en capitales espacées (« DÉPART », « RECOMMANDÉ »). */
@Composable
fun Eyebrow(text: String, color: Color = Palette.muted, modifier: Modifier = Modifier) {
    Text(text.uppercase(Texts.locale), style = Fonts.eyebrow, color = color, modifier = modifier, maxLines = 1)
}

/** Carte sombre aux coins arrondis, le bloc de base de l'app. */
@Composable
fun Card(
    modifier: Modifier = Modifier,
    padding: Dp = 16.dp,
    radius: Dp = 22.dp,
    color: Color = Palette.surface,
    content: @Composable ColumnScope.() -> Unit,
) {
    Column(
        modifier
            .clip(RoundedCornerShape(radius))
            .background(color)
            .padding(padding),
        content = content,
    )
}

/** Un toucher qui s'enfonce légèrement, comme les boutons de l'iPhone. */
@Composable
fun Modifier.pressable(scale: Float = 0.96f, enabled: Boolean = true, haptic: Boolean = false, onClick: () -> Unit): Modifier {
    val source = remember { MutableInteractionSource() }
    val pressed by source.collectIsPressedAsState()
    val reduced = com.anthoff.ligne.LigneApplication.model.reducedEffects
    val factor by animateFloatAsState(if (pressed && !reduced) scale else 1f, spring(dampingRatio = 0.7f, stiffness = 600f), label = "press")
    val feedback = LocalHapticFeedback.current
    return this
        .graphicsLayer { scaleX = factor; scaleY = factor }
        .clickable(interactionSource = source, indication = null, enabled = enabled) {
            if (haptic && com.anthoff.ligne.LigneApplication.model.haptics) feedback.performHapticFeedback(HapticFeedbackType.TextHandleMove)
            onClick()
        }
}

/** Bouton principal blanc, pleine largeur. */
@Composable
fun PrimaryButton(
    text: String,
    modifier: Modifier = Modifier,
    icon: ImageVector? = null,
    trailingIcon: Boolean = false,
    enabled: Boolean = true,
    onClick: () -> Unit,
) {
    Row(
        modifier
            .fillMaxWidth()
            .heightIn(min = 56.dp)
            .graphicsLayer { alpha = if (enabled) 1f else 0.5f }
            .clip(RoundedCornerShape(18.dp))
            .background(Palette.text)
            .pressable(0.98f, enabled, haptic = true, onClick = onClick)
            .padding(horizontal = 18.dp),
        horizontalArrangement = Arrangement.Center,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (icon != null && !trailingIcon) {
            Icon(icon, null, tint = Palette.background, modifier = Modifier.size(20.dp))
            Spacer(Modifier.width(10.dp))
        }
        Text(text, color = Palette.background, fontSize = 16.sp, fontWeight = FontWeight.Bold,
            textAlign = TextAlign.Center, modifier = Modifier.weight(1f, fill = false).padding(vertical = 8.dp))
        if (icon != null && trailingIcon) {
            Spacer(Modifier.width(10.dp))
            Icon(icon, null, tint = Palette.background, modifier = Modifier.size(20.dp))
        }
    }
}

/** Pastille discrète (heure, « Sans escaliers », lieux favoris). */
@Composable
fun ChipButton(
    text: String,
    modifier: Modifier = Modifier,
    icon: ImageVector? = null,
    isOn: Boolean = true,
    onLongClick: (() -> Unit)? = null,
    onClick: () -> Unit,
) {
    Row(
        modifier
            .heightIn(min = 36.dp)
            .clip(CircleShape)
            .background(Palette.surface)
            .border(1.dp, if (isOn) Palette.stroke else Palette.divider, CircleShape)
            .let { base ->
                if (onLongClick == null) base.pressable(0.94f, onClick = onClick)
                else base.combinedPressable(onClick, onLongClick)
            }
            .padding(horizontal = 13.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (icon != null) {
            Icon(icon, null, tint = if (isOn) Palette.text else Palette.muted, modifier = Modifier.size(16.dp))
            Spacer(Modifier.width(6.dp))
        }
        Text(
            text, color = if (isOn) Palette.text else Palette.muted, fontSize = 13.sp, fontWeight = FontWeight.SemiBold,
            maxLines = 1, overflow = TextOverflow.Ellipsis,
        )
    }
}

/** Toucher, ou appui long (renommer, retirer…). */
@Composable
fun Modifier.combinedPressable(onClick: () -> Unit, onLongClick: () -> Unit): Modifier {
    val feedback = LocalHapticFeedback.current
    return this.combinedClickable(onClick = onClick, onLongClick = {
        if (com.anthoff.ligne.LigneApplication.model.haptics) feedback.performHapticFeedback(HapticFeedbackType.LongPress)
        onLongClick()
    })
}

/** Bouton rond (retour, inverser départ et arrivée…). */
@Composable
fun CircleButton(
    icon: ImageVector,
    description: String,
    modifier: Modifier = Modifier,
    size: Dp = 44.dp,
    background: Color = Palette.surface,
    tint: Color = Palette.text,
    border: Boolean = false,
    onClick: () -> Unit,
) {
    Box(
        modifier
            .size(size)
            .clip(CircleShape)
            .background(background)
            .let { if (border) it.border(1.dp, Palette.stroke, CircleShape) else it }
            .pressable(0.92f, haptic = true, onClick = onClick)
            .semantics { contentDescription = description },
        contentAlignment = Alignment.Center,
    ) {
        Icon(icon, null, tint = tint, modifier = Modifier.size(size * 0.45f))
    }
}

/** Pastille de ligne aux couleurs officielles : rond pour le métro, carré arrondi sinon. */
@Composable
fun LineBadge(line: LineInfo, size: Dp = 24.dp, modifier: Modifier = Modifier) {
    val shape: Shape = if (line.mode == TransitMode.metro) CircleShape else RoundedCornerShape(size * 0.28f)
    val code = line.code.ifEmpty { "?" }
    val density = LocalDensity.current
    val fontSize = with(density) { (size * (if (code.length > 2) 0.4f else 0.5f)).toSp() }
    Box(
        modifier
            .height(size)
            .widthIn(min = size)
            .clip(shape)
            .background(hex(line.colorHex))
            .padding(horizontal = if (line.mode == TransitMode.bus || code.length > 2) size * 0.2f else 0.dp)
            .semantics { contentDescription = line.displayName },
        contentAlignment = Alignment.Center,
    ) {
        Text(
            code, color = hex(line.textColorHex), fontSize = fontSize, fontFamily = Fonts.condensed,
            fontWeight = FontWeight.Black, maxLines = 1, textAlign = TextAlign.Center,
        )
    }
}

/** Point vert qui pulse : la donnée est en temps réel. */
@Composable
fun LiveDot(color: Color = Palette.live, size: Dp = 8.dp) {
    if (com.anthoff.ligne.LigneApplication.model.reducedEffects) {
        Canvas(Modifier.size(size)) { drawCircle(color) }
        return
    }
    val transition = rememberInfiniteTransition(label = "live")
    val progress by transition.animateFloat(
        0f, 1f, infiniteRepeatable(tween(1800, easing = LinearEasing), RepeatMode.Restart), label = "pulse",
    )
    Canvas(Modifier.size(size)) {
        val r = this.size.minDimension / 2
        drawCircle(color.copy(alpha = 0.9f * (1 - progress)), radius = r * (0.6f + 2f * progress))
        drawCircle(color, radius = r)
    }
}

/** Barre horizontale proportionnelle aux sections du trajet (marche en pointillés). */
@Composable
fun SegmentBar(journey: Journey, modifier: Modifier = Modifier, height: Dp = 8.dp) {
    val legs = journey.meaningfulLegs.filter { it.kind != Leg.Kind.wait }
    val reveal = remember(journey.id) { Animatable(0f) }
    LaunchedEffect(journey.id) { reveal.animateTo(1f, spring(dampingRatio = 0.85f, stiffness = 120f)) }
    Canvas(modifier.fillMaxWidth().height(height)) {
        val total = legs.sumOf { it.duration }.coerceAtLeast(1.0)
        val spacing = 3.dp.toPx()
        val h = this.size.height
        val usable = (this.size.width - spacing * (legs.size - 1).coerceAtLeast(0)).coerceAtLeast(0f)
        var x = 0f
        val limit = this.size.width * reveal.value
        for (leg in legs) {
            val w = maxOf(h, usable * (leg.duration / total).toFloat())
            val visible = (limit - x).coerceIn(0f, w)
            if (visible > 0f) {
                val line = leg.line
                if (line != null) {
                    drawRoundRect(hex(line.colorHex), Offset(x, 0f), Size(visible, h), CornerRadius(h / 2))
                } else {
                    var dx = 0f
                    val dash = 3.dp.toPx()
                    while (dx < visible) {
                        drawRect(Palette.walk.copy(alpha = 0.8f), Offset(x + dx, 0f), Size(minOf(dash, visible - dx), h))
                        dx += dash * 2
                    }
                }
            }
            x += w + spacing
        }
    }
}

/** Résumé compact : marche 3 min, métro 9, marche 5 min, RER A. */
@Composable
fun LegChain(journey: Journey, modifier: Modifier = Modifier) {
    val legs = journey.meaningfulLegs.filter { it.kind != Leg.Kind.wait }
    Row(
        modifier.horizontalScroll(rememberScrollState()).semantics { contentDescription = journey.lines.joinToString(t(", puis ")) { it.displayName } },
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        legs.forEachIndexed { index, leg ->
            if (index > 0) Icon(Icons.Rounded.ChevronRight, null, tint = Palette.faint, modifier = Modifier.size(14.dp))
            val line = leg.line
            if (line != null) {
                LineBadge(line, 24.dp)
            } else {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.AutoMirrored.Rounded.DirectionsWalk, null, tint = Palette.muted, modifier = Modifier.size(15.dp))
                    Text(t("%lld min", maxOf(1, LigneFormat.minutes(leg.duration))), color = Palette.muted, fontSize = 13.sp, fontWeight = FontWeight.Medium)
                }
            }
        }
    }
}

/** Encadré d'information trafic, en orange. */
@Composable
fun TrafficAlert(title: String, message: String, modifier: Modifier = Modifier) {
    Row(
        modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(16.dp))
            .background(Palette.warningBackground)
            .padding(horizontal = 14.dp, vertical = 12.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Icon(Icons.Rounded.WarningAmber, null, tint = Palette.warning, modifier = Modifier.size(18.dp))
        Text(
            buildAnnotatedString {
                withStyle(SpanStyle(fontWeight = FontWeight.Bold, color = Palette.warningTitle)) { append(title) }
                append(" · $message")
            },
            color = Palette.warningText, fontSize = 13.sp, lineHeight = 18.sp,
        )
    }
}

/**
 * Bandeau d'information : trois lignes au plus, touché pour le lire en entier, croix pour le masquer.
 * Orange pour une alerte, vert pour une confirmation.
 */
@Composable
fun NoticeBanner(message: String, isInfo: Boolean = false, modifier: Modifier = Modifier, onDismiss: () -> Unit) {
    var expanded by rememberSaveable(message) { mutableStateOf(false) }
    val accent = if (isInfo) Palette.live else Palette.warning
    Row(
        modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(16.dp))
            .background((if (isInfo) Palette.surfaceRaised else Palette.warningBackground).copy(alpha = 0.97f))
            .padding(start = 14.dp, end = 4.dp, top = 2.dp, bottom = 2.dp),
        verticalAlignment = Alignment.Top,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Icon(
            if (isInfo) Icons.Rounded.CheckCircle else Icons.Rounded.WarningAmber, null, tint = accent,
            modifier = Modifier.padding(top = 8.dp).size(16.dp),
        )
        Text(
            message,
            color = if (isInfo) Palette.text else Palette.warningText,
            fontSize = 14.sp, fontWeight = FontWeight.Medium, lineHeight = 19.sp,
            maxLines = if (expanded) Int.MAX_VALUE else 3, overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f).padding(vertical = 6.dp).clickable { expanded = !expanded },
        )
        Box(
            Modifier.size(32.dp).clip(CircleShape).clickable(onClick = onDismiss)
                .semantics { contentDescription = t("Masquer l'information") },
            contentAlignment = Alignment.Center,
        ) {
            Icon(Icons.Rounded.Close, null, tint = (if (isInfo) Palette.muted else Palette.warningText).copy(alpha = 0.8f), modifier = Modifier.size(14.dp))
        }
    }
}

/** Petit badge « DÉMO » pour ne jamais confondre données d'exemple et réelles. */
@Composable
fun DemoBadge() {
    Box(Modifier.clip(CircleShape).background(Palette.warningBackground).padding(horizontal = 8.dp, vertical = 4.dp)) {
        Eyebrow(t("Démo"), Palette.warning)
    }
}

/** « En direct », en vert. */
@Composable
fun LiveBadge() {
    Row(
        Modifier.clip(CircleShape).background(Palette.liveBackground).padding(horizontal = 11.dp, vertical = 7.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        LiveDot()
        Text(t("En direct"), color = Palette.live, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
    }
}

/** Écran vide (aucun résultat, erreur) : un titre, un message, des actions. */
@Composable
fun EmptyState(
    title: String,
    message: String? = null,
    modifier: Modifier = Modifier,
    actions: (@Composable RowScope.() -> Unit)? = null,
) {
    Column(
        modifier.fillMaxWidth().padding(vertical = 24.dp, horizontal = 8.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        PositionMascot(sad = actions != null)
        Text(title, color = Palette.text, fontSize = 17.sp, fontWeight = FontWeight.Bold, textAlign = TextAlign.Center)
        if (message != null) {
            Text(message, color = Palette.muted, fontSize = 14.sp, textAlign = TextAlign.Center, lineHeight = 19.sp)
        }
        if (actions != null) {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), content = actions)
        }
    }
}

/** Carte grise animée pendant le chargement. */
@Composable
fun SkeletonCard() {
    val alpha = if (com.anthoff.ligne.LigneApplication.model.reducedEffects) 0.8f else {
        val transition = rememberInfiniteTransition(label = "skeleton")
        transition.animateFloat(1f, 0.5f, infiniteRepeatable(tween(900), RepeatMode.Reverse), label = "dim").value
    }
    Card(Modifier.fillMaxWidth().graphicsLayer { this.alpha = alpha }, padding = 18.dp, radius = 24.dp) {
        Box(Modifier.width(110.dp).height(30.dp).clip(RoundedCornerShape(6.dp)).background(Palette.track))
        Spacer(Modifier.height(14.dp))
        Box(Modifier.fillMaxWidth().height(8.dp).clip(CircleShape).background(Palette.track))
        Spacer(Modifier.height(14.dp))
        Box(Modifier.width(180.dp).height(22.dp).clip(RoundedCornerShape(6.dp)).background(Palette.track))
    }
}

/** Petite roue de chargement. */
@Composable
fun Spinner(size: Dp = 18.dp, color: Color = Palette.text) {
    CircularProgressIndicator(Modifier.size(size), color = color, strokeWidth = 2.dp)
}

/** Trait de séparation. */
@Composable
fun Divider(modifier: Modifier = Modifier) {
    Box(modifier.fillMaxWidth().height(0.7.dp).background(Palette.stroke))
}

/** Titre d'une section (« Récents », « Mes lignes »). */
@Composable
fun SectionTitle(text: String, modifier: Modifier = Modifier) {
    Text(text, color = Palette.text, fontSize = 15.sp, fontWeight = FontWeight.Bold, modifier = modifier)
}

/** Écrit « 34 min » en gros, comme le titre d'une carte d'itinéraire. */
@Composable
fun BigDuration(seconds: Double, size: Int = 30) {
    Text(LigneFormat.duration(seconds), style = Fonts.display(size.sp))
}

/** Une ligne d'un réglage : titre, sous-titre, contenu à droite. */
@Composable
fun SettingRow(
    title: String,
    subtitle: String? = null,
    modifier: Modifier = Modifier,
    onClick: (() -> Unit)? = null,
    trailing: (@Composable () -> Unit)? = null,
) {
    Row(
        modifier
            .fillMaxWidth()
            .let { if (onClick != null) it.clickable(onClick = onClick) else it }
            .padding(horizontal = 16.dp, vertical = 12.dp)
            .defaultMinSize(minHeight = 28.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f)) {
            Text(title, color = Palette.text, fontSize = 16.sp)
            if (subtitle != null) Text(subtitle, color = Palette.muted, fontSize = 13.sp, lineHeight = 17.sp)
        }
        if (trailing != null) {
            Spacer(Modifier.width(12.dp))
            trailing()
        } else if (onClick != null) {
            Icon(Icons.Rounded.ChevronRight, null, tint = Palette.faint, modifier = Modifier.size(19.dp))
        }
    }
}

/** Le cadre d'un groupe de réglages, avec son titre et son pied de page. */
@Composable
fun SettingsGroup(title: String? = null, footer: String? = null, content: @Composable ColumnScope.() -> Unit) {
    Column(Modifier.fillMaxWidth()) {
        if (title != null) GroupTitle(title)
        Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(22.dp)).background(Palette.surface), content = content)
        if (footer != null) {
            Text(footer, color = Palette.faint, fontSize = 12.sp, lineHeight = 16.sp, modifier = Modifier.padding(start = 16.dp, end = 16.dp, top = 8.dp))
        }
    }
}


/** Choix exclusif en pastilles côte à côte (« Partir à » / « Arriver à », tri des itinéraires). */
@Composable
fun <T> SegmentedChoice(
    options: List<Pair<T, String>>, selected: T, modifier: Modifier = Modifier,
    pill: Boolean = false, icons: List<ImageVector> = emptyList(), highlight: Color = Palette.track,
    onSelect: (T) -> Unit,
) {
    val frame = if (pill) CircleShape else RoundedCornerShape(13.dp)
    Row(
        modifier.fillMaxWidth().height(IntrinsicSize.Min).clip(frame)
            .background(if (pill) Color(0xFF282B32) else Palette.surface).padding(3.dp),
    ) {
        for ((index, option) in options.withIndex()) {
            val (value, label) = option
            val on = value == selected
            Box(
                Modifier.weight(1f).fillMaxHeight().heightIn(min = if (pill) 30.dp else 36.dp)
                    .clip(if (pill) CircleShape else RoundedCornerShape(10.dp))
                    .background(if (!on) Color.Transparent else if (pill) Color(0xFF63646A) else highlight)
                    .pressable(0.97f) { onSelect(value) }
                    .semantics { this.selected = on; role = Role.Tab }
                    .padding(vertical = 5.dp, horizontal = 3.dp),
                contentAlignment = Alignment.Center,
            ) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    icons.getOrNull(index)?.let { icon ->
                        Icon(icon, null, modifier = Modifier.size(16.dp), tint = if (on) Palette.text else Palette.muted)
                    }
                    Text(label, color = if (on || pill) Palette.text else Palette.muted,
                        fontSize = if (icons.isEmpty()) 12.sp else 14.sp, fontWeight = if (on) FontWeight.SemiBold else FontWeight.Medium,
                        textAlign = TextAlign.Center, lineHeight = 16.sp)
                }
            }
        }
    }
}
