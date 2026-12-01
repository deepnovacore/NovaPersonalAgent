package com.nova.nova_mobile.phone.a11y

import com.nova.nova_mobile.phone.PhoneActionErrors
import com.nova.nova_mobile.phone.PhoneSnapshot
import com.nova.nova_mobile.phone.PhoneTier
import com.nova.nova_mobile.phone.UiElement
import com.nova.nova_mobile.phone.shell.INovaShell
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class VirtualScopeTest {
    private val scope = VirtualScope("com.example.shop", "com.nova.nova_mobile", "com.example.keyboard",
        setOf("com.android.permissioncontroller", "com.vendor.permissions", "com.android.intentresolver"))

    @Test fun onlyTheTargetAndSystemMediatorsAreInScope() {
        assertTrue(scope.allows("com.example.shop"))
        assertTrue(scope.allows("com.android.permissioncontroller"))
        assertTrue(scope.allows("com.vendor.permissions"))
        assertTrue(scope.allows("android"))
        assertTrue(scope.allows("com.android.systemui"))
        assertTrue(scope.allows("com.android.intentresolver"))
        assertTrue(scope.allows("com.example.keyboard"))
        assertFalse(scope.allows("com.example.other"))
        assertFalse(scope.allows("com.nova.nova_mobile"))
        assertFalse(scope.allows(null))
    }

    @Test fun withoutResolvedMediatorsOnlyThePlatformItselfIsOne() {
        val bare = VirtualScope("com.example.shop", "com.nova.nova_mobile", null)
        assertTrue(bare.allows("android"))
        assertFalse(bare.allows("com.android.permissioncontroller"))
    }

    @Test fun aPageInsideTheRunsOwnTaskIsInScopeButNovaNeverIs() {
        assertFalse(scope.allows("com.example.login.sdk"))
        assertTrue(scope.allows("com.example.login.sdk", inRunTask = true))
        assertFalse(scope.allows("com.nova.nova_mobile", inRunTask = true))
        assertFalse(scope.allows(null, inRunTask = true))
    }

    @Test fun mediatorsAreTheSystemHandlersOfTheStandardIntents() {
        val asked = mutableListOf<MediatorIntent>()
        val found = VirtualScope.resolveMediators { intent ->
            asked += intent
            when (intent.action) {
                // An OEM permission UI beside the AOSP one, and a user-installed app claiming the same intent.
                "android.content.pm.action.REQUEST_PERMISSIONS" ->
                    listOf("com.android.permissioncontroller" to true, "com.vendor.permissions" to true, "com.example.fake" to false)
                "android.intent.action.CHOOSER" -> listOf("com.android.intentresolver" to true)
                "android.intent.action.OPEN_DOCUMENT" -> throw SecurityException("not visible")
                else -> emptyList()
            }
        }
        assertEquals(setOf("com.android.permissioncontroller", "com.vendor.permissions", "com.android.intentresolver"), found)
        assertEquals(VirtualScope.MEDIATOR_INTENTS, asked)
        assertEquals("*/*", asked.single { it.action == "android.intent.action.OPEN_DOCUMENT" }.type)
    }

    @Test fun openAppAcceptsOnlyTheTarget() {
        scope.checkOpenApp("com.example.shop")
        for (name in listOf("com.example.other", "com.nova.nova_mobile", "com.android.settings")) {
            try { scope.checkOpenApp(name); fail("opened $name") } catch (e: IllegalStateException) {
                assertEquals(PhoneActionErrors.APP_NOT_ALLOWED, e.message)
            }
        }
    }

    @Test fun novaItselfCanNeverBeTheTarget() {
        try { VirtualScope("com.nova.nova_mobile", "com.nova.nova_mobile", null); fail("own package accepted") } catch (e: IllegalArgumentException) {
            assertEquals(PhoneActionErrors.APP_NOT_ALLOWED, e.message)
        }
    }

    @Test fun defaultImePackageComesFromTheComponentName() {
        assertEquals("com.example.keyboard", VirtualScope.imePackage("com.example.keyboard/.LatinIME"))
        assertNull(VirtualScope.imePackage(null))
        assertNull(VirtualScope.imePackage(""))
    }

    @Test fun startResultsMapToContractCodes() {
        assertNull(startAppError(INovaShell.START_OK))
        assertEquals(PhoneActionErrors.APP_IN_USE_ON_MAIN, startAppError(INovaShell.START_IN_USE_ON_MAIN))
        assertEquals(PhoneActionErrors.APP_NOT_LAUNCHABLE, startAppError(INovaShell.START_NOT_FOUND))
        assertEquals(PhoneActionErrors.DISPLAY_UNAVAILABLE, startAppError(INovaShell.START_ERROR))
        assertEquals(PhoneActionErrors.DISPLAY_UNAVAILABLE, startAppError(INovaShell.START_IN_USE_BY_OTHER))
    }

    @Test fun tierIsVirtualOnlyWithApi31AccessibilityAndARunningHelper() {
        assertEquals(PhoneTier.VIRTUAL, phoneTierFor(31, accessibility = true, helperRunning = true, experimentalAcknowledged = true))
        assertEquals(PhoneTier.VIRTUAL, phoneTierFor(35, accessibility = true, helperRunning = true, experimentalAcknowledged = false))
        assertEquals(PhoneTier.MAIN, phoneTierFor(30, accessibility = true, helperRunning = true, experimentalAcknowledged = true))
        assertEquals(PhoneTier.MAIN, phoneTierFor(34, accessibility = false, helperRunning = true, experimentalAcknowledged = true))
        assertEquals(PhoneTier.MAIN, phoneTierFor(34, accessibility = true, helperRunning = false, experimentalAcknowledged = true))
    }

    @Test fun android12And13NeedTheExperimentalAcknowledgement() {
        for (api in 31..33) {
            assertEquals(PhoneTier.MAIN, phoneTierFor(api, accessibility = true, helperRunning = true, experimentalAcknowledged = false))
            assertEquals(PhoneTier.VIRTUAL, phoneTierFor(api, accessibility = true, helperRunning = true, experimentalAcknowledged = true))
        }
        assertEquals(PhoneTier.VIRTUAL, phoneTierFor(34, accessibility = true, helperRunning = true, experimentalAcknowledged = false))
        assertEquals("phone.experimental_ack", PHONE_EXPERIMENTAL_ACK)
    }

    @Test fun admissionNeverFallsBackToMainWhenAnEligibleHelperIsMissing() {
        for (api in listOf(31, 33, 34, 35)) {
            try { phoneTierForAdmission(api, true, false, true); fail("fell back on API $api") }
            catch (e: IllegalStateException) { assertEquals("helper_unavailable", e.message) }
            assertEquals(PhoneTier.VIRTUAL, phoneTierForAdmission(api, true, true, true))
        }
        assertEquals(PhoneTier.MAIN, phoneTierForAdmission(30, true, false, true))
        assertEquals(PhoneTier.MAIN, phoneTierForAdmission(33, true, false, false))
        assertEquals(PhoneTier.MAIN, phoneTierForAdmission(34, false, false, true))
    }

    @Test fun snapshotWireShapeMatchesTheContract() {
        val element = UiElement("@e1", "EditText", "Password", listOf(1, 2, 3, 4), "password_input", clickable = true,
            editable = true, scrollable = false, focused = true, secret = true)
        val plain = element.copy(ref = "@e2", resourceId = null, secret = false, name = "Like", checkable = true, checked = true, selected = true, enabled = false, stateDescription = "Liked")
        val json = PhoneSnapshot("ph-1", "com.example.shop", 1080, 2400, listOf(element, plain), "YWJj", changedDuringRead = false, secureFrame = true).toJson()
        assertEquals(setOf("snapshot_id", "tier", "package", "width", "height", "elements", "image", "changed_during_read", "secure_frame", "dark_region"), json.keys().asSequence().toSet())
        assertFalse(json.getBoolean("dark_region"))
        assertEquals("virtual", json.getString("tier"))
        val first = json.getJSONArray("elements").getJSONObject(0)
        assertEquals(setOf("ref", "role", "name", "bounds", "resource_id", "clickable", "editable", "scrollable", "focused", "secret", "checkable", "checked", "selected", "enabled"), first.keys().asSequence().toSet())
        val liked = json.getJSONArray("elements").getJSONObject(1)
        assertTrue(liked.getBoolean("checkable"))
        assertTrue(liked.getBoolean("checked"))
        assertTrue(liked.getBoolean("selected"))
        assertFalse(liked.getBoolean("enabled"))
        assertEquals("Liked", liked.getString("state_description"))
        assertEquals(4, first.getJSONArray("bounds").length())
        assertFalse(json.getJSONArray("elements").getJSONObject(1).has("resource_id"))
        assertFalse(PhoneSnapshot("ph-2", null, 1, 1, emptyList(), "", false, false).toJson().has("package"))
    }
}
