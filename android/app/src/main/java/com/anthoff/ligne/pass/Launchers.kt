package com.anthoff.ligne.pass

import android.content.ComponentName
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import com.anthoff.ligne.R

data class Launcher(val name: String, val image: Int)
val launchers = listOf(
    Launcher("Default", R.mipmap.ic_launcher),
    Launcher("PassMascotBlue", R.mipmap.passmascotblue),
    Launcher("PassMascotMint", R.mipmap.passmascotmint),
    Launcher("PassMascotPurple", R.mipmap.passmascotpurple),
    Launcher("PassMascotCoral", R.mipmap.passmascotcoral),
    Launcher("PassMascotSun", R.mipmap.passmascotsun),
    Launcher("PassMascotPink", R.mipmap.passmascotpink),
    Launcher("PassTrainBlue", R.mipmap.passtrainblue),
    Launcher("PassTrainMint", R.mipmap.passtrainmint),
    Launcher("PassTrainPurple", R.mipmap.passtrainpurple),
    Launcher("PassTrainCoral", R.mipmap.passtraincoral),
    Launcher("PassTrainSun", R.mipmap.passtrainsun),
    Launcher("PassTrainPink", R.mipmap.passtrainpink),
    Launcher("PassTicketBlue", R.mipmap.passticketblue),
    Launcher("PassTicketMint", R.mipmap.passticketmint),
    Launcher("PassTicketPurple", R.mipmap.passticketpurple),
    Launcher("PassTicketCoral", R.mipmap.passticketcoral),
    Launcher("PassTicketSun", R.mipmap.passticketsun),
    Launcher("PassTicketPink", R.mipmap.passticketpink),
    Launcher("PassBusBlue", R.mipmap.passbusblue),
    Launcher("PassBusMint", R.mipmap.passbusmint),
    Launcher("PassBusPurple", R.mipmap.passbuspurple),
    Launcher("PassBusCoral", R.mipmap.passbuscoral),
    Launcher("PassBusSun", R.mipmap.passbussun),
    Launcher("PassBusPink", R.mipmap.passbuspink),
    Launcher("PassMetroBlue", R.mipmap.passmetroblue),
    Launcher("PassMetroMint", R.mipmap.passmetromint),
    Launcher("PassMetroPurple", R.mipmap.passmetropurple),
    Launcher("PassMetroCoral", R.mipmap.passmetrocoral),
    Launcher("PassMetroSun", R.mipmap.passmetrosun),
    Launcher("PassMetroPink", R.mipmap.passmetropink),
)

private fun Context.alias(icon: Launcher) = ComponentName(packageName, "$packageName.launcher." + icon.name)

fun Context.currentIcon(): Launcher = launchers.drop(1).firstOrNull {
    packageManager.getComponentEnabledSetting(alias(it)) == PackageManager.COMPONENT_ENABLED_STATE_ENABLED
} ?: launchers.first()

fun Context.chooseIcon(icon: Launcher) {
    val old = currentIcon()
    if (icon == old) return
    val enabled = PackageManager.COMPONENT_ENABLED_STATE_ENABLED
    val disabled = PackageManager.COMPONENT_ENABLED_STATE_DISABLED
    val flag = PackageManager.DONT_KILL_APP
    if (Build.VERSION.SDK_INT >= 33) {
        packageManager.setComponentEnabledSettings(listOf(
            PackageManager.ComponentEnabledSetting(alias(icon), enabled, flag),
            PackageManager.ComponentEnabledSetting(alias(old), disabled, flag),
        ))
    } else {
        packageManager.setComponentEnabledSetting(alias(icon), enabled, flag)
        try {
            packageManager.setComponentEnabledSetting(alias(old), disabled, flag)
        } catch (error: RuntimeException) {
            packageManager.setComponentEnabledSetting(alias(icon), disabled, flag)
            throw error
        }
    }
}
