package com.nova.nova_mobile.calls

import com.nova.nova_mobile.calls.AnswerPolicy.Decision.ASK
import com.nova.nova_mobile.calls.AnswerPolicy.Decision.IGNORE
import java.io.File
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element

class CallAnsweringTest {
    private fun decide(number: String?, contacts: Boolean? = false, always: Set<String> = emptySet(), never: Set<String> = emptySet(),
                       enabled: Boolean = true, scope: AnswerPolicy.Scope = AnswerPolicy.Scope.UNKNOWN) =
        AnswerPolicy.decide(number, contacts, always, never, enabled, scope)

    @Test fun allScopeOffersContactsTooButNeverStillWins() {
        val all = AnswerPolicy.Scope.ALL
        assertEquals(ASK, decide("10086", contacts = true, scope = all))
        assertEquals(ASK, decide(null, contacts = null, scope = all))
        assertEquals(IGNORE, decide("10086", contacts = true, never = setOf("10086"), scope = all))
        assertEquals(IGNORE, decide("10086", scope = all, enabled = false))
    }

    @Test fun listedScopeOffersOnlyTheAlwaysList() {
        val listed = AnswerPolicy.Scope.LISTED
        assertEquals(ASK, decide("10086", contacts = true, always = setOf("100 86"), scope = listed))
        assertEquals(IGNORE, decide("10087", contacts = false, always = setOf("10086"), scope = listed))
        assertEquals(IGNORE, decide(null, contacts = null, always = setOf("10086"), scope = listed))
        assertEquals(IGNORE, decide("10086", always = setOf("10086"), never = setOf("10086"), scope = listed))
    }

    @Test fun configFromDartFallsBackToTheSafeDefaults() {
        val sent = AnsweringConfig.fromArgs(mapOf("enabled" to true, "mode" to "auto", "waitSeconds" to 10, "scope" to "listed"))
        assertTrue(sent.auto); assertEquals(10, sent.waitSeconds); assertEquals(AnswerPolicy.Scope.LISTED, sent.scope)
        val odd = AnsweringConfig.fromArgs(mapOf("enabled" to true, "mode" to "always", "waitSeconds" to 1, "scope" to "everyone"))
        assertFalse(odd.auto); assertEquals(5, odd.waitSeconds); assertEquals(AnswerPolicy.Scope.UNKNOWN, odd.scope)
    }

    @Test fun peekShowsTheOpenCallWithoutHandingItOut() {
        val book = OfferBook<String>()
        book.open("a", "call")
        assertEquals("call", book.peek("a"))
        assertNull(book.peek("b"))
        assertFalse(book.answerable("a", 0))
        book.decline("a")
        assertNull(book.peek("a"))
    }

    @Test fun disabledIgnoresEverything() {
        for (contacts in listOf(true, false, null)) for (number in listOf(null, "", "10086", "+15555550100")) {
            assertEquals(IGNORE, decide(number, contacts, always = setOf("10086", "+15555550100"), enabled = false))
        }
    }

    @Test fun neverWinsOverEverything() {
        assertEquals(IGNORE, decide("10086", contacts = false, always = setOf("10086"), never = setOf("10086")))
        assertEquals(IGNORE, decide("10086", contacts = null, never = setOf("100-86")))
        assertEquals(IGNORE, decide("+8610000000000", never = setOf("100 0000 0000")))
    }

    @Test fun chosenNumbersCountOnlyInChosenNumbersScope() {
        val listed = AnswerPolicy.Scope.LISTED
        assertEquals(ASK, decide("0086 10000000000", contacts = true, always = setOf("10000000000"), scope = listed))
        // An old "always ask" entry is hidden outside that scope, so it never lets NearSide take a contact there.
        assertEquals(IGNORE, decide("10086", contacts = true, always = setOf("10086")))
        assertEquals(ASK, decide("10086", contacts = false, always = setOf("10086")))
    }

    @Test fun contactsAreLeftAloneStrangersAreAsked() {
        assertEquals(IGNORE, decide("10086", contacts = true))
        assertEquals(ASK, decide("10086", contacts = false))
        assertEquals(ASK, decide("10086", contacts = null))
    }

    @Test fun hiddenNumbersAreAsked() {
        for (hidden in listOf(null, "", "  ", "anonymous", "Unknown")) {
            assertEquals(hidden, ASK, decide(hidden, contacts = null))
            assertEquals(hidden, ASK, decide(hidden, contacts = false, never = setOf("10086")))
        }
    }

    @Test fun matchKeyStripsSeparatorsAndTheChinaPrefix() {
        assertEquals("10000000000", AnswerPolicy.matchKey("+86 100-0000-0000"))
        assertEquals("10000000000", AnswerPolicy.matchKey("0086 (100) 0000.0000"))
        assertEquals("10000000000", AnswerPolicy.matchKey("10000000000"))
        assertEquals("+15555550100", AnswerPolicy.matchKey("+1 (555) 555-0100"))
        assertEquals("10086", AnswerPolicy.matchKey("100 86"))
    }

    @Test fun invalidNumbersNeverMatch() {
        for (bad in listOf(null, "", "12", "+86", "+8612", "0086", "*#06#", "10086,1", "abc", "1".repeat(16), "+1+2345"))
            assertNull(bad, AnswerPolicy.matchKey(bad))
        assertEquals(ASK, decide("+8612", never = setOf("+8612", "12")))
    }

    @Test fun neverMatchesBySuffix() {
        assertEquals(ASK, decide("10000000000", contacts = false, never = setOf("00000", "0000000", "0000")))
        assertEquals(ASK, decide("8610000000000", contacts = false, never = setOf("10000000000")))
        assertEquals(ASK, decide("+15555550100", contacts = false, never = setOf("5555550100")))
        assertEquals(IGNORE, decide("38000", never = setOf("38000")))
    }

    @Test fun configuredListsKeepValidDistinctNumbersUpToTheCap() {
        val raw = listOf("+86 100 0000 0000", "10000000000", "abc", 42, null, "10086", "*#06#", "100-86")
        assertEquals(setOf("+8610000000000", "10086"), AnsweringConfig.numbers(raw))
        val many = (0 until 150).map { "+1555555%04d".format(it) }
        assertEquals(AnsweringConfig.MAX_NUMBERS, AnsweringConfig.numbers(many).size)
        assertTrue(AnsweringConfig.numbers(null).isEmpty())
    }

    @Test fun acceptedOfferIsAnsweredOnce() {
        val book = OfferBook<String>()
        assertNull(book.open("a", "call"))
        assertTrue(book.accept("a", now = 1_000))
        assertFalse(book.accept("a", now = 1_001))
        assertTrue(book.answerable("a", 1_500))
        assertEquals("call", book.take("a", 1_500))
        assertNull(book.take("a", 1_600))
        assertFalse(book.answerable("a", 1_600))
        assertNull(book.sweep(1_700) { true })
    }

    @Test fun noCallWithoutTheOwnersAccept() {
        val book = OfferBook<String>()
        book.open("a", "call")
        for (now in listOf(0L, 5_000L, 60_000L)) {
            assertFalse(book.answerable("a", now))
            assertNull(book.take("a", now))
        }
        assertNull(book.sweep(60_000) { true })
        assertFalse(book.accept("other", 0))
        assertNull(book.take("other", 0))
        assertEquals(OfferBook.Gone("a", accepted = false), book.decline("a"))
    }

    @Test fun acceptanceExpiresAfterTenSeconds() {
        val book = OfferBook<String>()
        book.open("a", "call"); book.accept("a", now = 1_000)
        assertNull(book.sweep(10_999) { true })
        assertTrue(book.answerable("a", 10_999))
        assertFalse(book.answerable("a", 11_000))
        assertNull(book.take("a", 11_000))
        assertEquals(OfferBook.Gone("a", accepted = true), book.sweep(11_000) { true })
        assertNull(book.sweep(11_001) { true })
    }

    @Test fun offerEndsWhenTheCallStopsRinging() {
        val book = OfferBook<String>()
        book.open("a", "call")
        assertNull(book.sweep(0) { it == "call" })
        assertEquals(OfferBook.Gone("a", accepted = false), book.sweep(1) { false })
        book.open("b", "call"); book.accept("b", 0)
        assertEquals(OfferBook.Gone("b", accepted = true), book.sweep(1) { false })
        assertNull(book.take("b", 2))
    }

    @Test fun newOfferReplacesTheOldOneAndDeclineEndsIt() {
        val book = OfferBook<String>()
        book.open("a", "one"); book.accept("a", 0)
        assertEquals(OfferBook.Gone("a", accepted = true), book.open("b", "two"))
        assertNull(book.take("a", 1))
        assertNull(book.decline("a"))
        assertEquals(OfferBook.Gone("b", accepted = false), book.decline("b"))
        assertNull(book.close())
    }

    @Test fun captionsAreRateLimitedAndTheLatestWins() {
        val gate = CaptionGate()
        assertEquals(0L, gate.put("one", now = 0))
        assertEquals("one", gate.flush(0))
        assertEquals(700L, gate.put("two", now = 300))
        assertNull(gate.put("three", now = 500))
        assertEquals("three", gate.flush(1_000))
        assertNull(gate.flush(1_000))
        assertEquals(0L, gate.put("four", now = 5_000))
    }

    @Test fun captionsAreTruncatedTo120Chars() {
        val gate = CaptionGate()
        gate.put("x".repeat(500), 0)
        assertEquals(120, gate.flush(0)!!.length)
        gate.put("  a\n b  ", 0)
        assertEquals("a b", gate.flush(0))
        gate.put("y".repeat(120), 0)
        assertEquals("y".repeat(120), gate.flush(0))
    }

    /**
     * The only path to Call.answer: an accepted offer (the receiver's tap, or auto answer the owner turned on),
     * then Dart's answer taking it.
     */
    @Test fun nothingAnswersACallButTheOwnersTap() {
        val sources = File("src/main/kotlin").walk().filter { it.extension == "kt" }.associate { it.name to it.readText() }
        fun count(pattern: String) = sources.mapValues { (_, text) -> Regex(pattern).findAll(text).count() }.filterValues { it > 0 }
        assertEquals(mapOf("CallLine.kt" to 1), count("""\.answer\(VideoProfile"""))
        assertEquals(mapOf("CallRun.kt" to 1), count("""\.answer\(\)"""))
        assertEquals(mapOf("CallRun.kt" to 1), count("""[^ ]claimIncoming\("""))
        assertEquals(mapOf("CallRun.kt" to 1), count("""CallAnswering\.take\("""))
        assertEquals(mapOf("CallAnswering.kt" to 1), count("""offers\.accept\("""))
        assertEquals(mapOf("CallAnswering.kt" to 1), count("""CallAnswering\.accept\("""))
        assertTrue(Regex("""CallAnswering\.ACCEPT -> CallAnswering\.accept\(""").containsMatchIn(sources.getValue("CallAnswering.kt")))
        val answer = sources.getValue("CallRun.kt").substringAfter("fun answer(").substringBefore("private fun launch(")
        assertTrue(answer.indexOf("CallAnswering.take(") in 0 until answer.indexOf("claimIncoming("))
        assertTrue(answer.indexOf("claimIncoming(") < answer.indexOf(".answer()"))
        assertTrue(sources.none { (_, text) -> "acceptRingingCall" in text })
        for (forbidden in listOf("setFullScreenIntent", "setTimeoutAfter", "postDelayed(::accept", "postDelayed(::grant"))
            assertFalse(forbidden, forbidden in sources.getValue("CallAnswering.kt"))
        // Auto answer re-reads the owner's choice when the wait ends, and grants nothing else.
        val source = sources.getValue("CallAnswering.kt")
        val auto = source.substringAfter("private fun autoAnswer(").substringBefore("\n    }")
        val grant = auto.indexOf("grant(")
        assertTrue(auto.indexOf("AnsweringConfig.load(") in 0 until grant)
        assertTrue(auto.indexOf("!config.enabled || !config.auto") in 0 until grant)
        assertTrue("scope and lists are decided again", auto.indexOf("AnswerPolicy.decide(") in 0 until grant)
        // No countdown runs unless the owner can see it and say "I'll answer".
        val ask = source.substringAfter("private fun ask(").substringBefore("\n    }")
        assertTrue(ask.indexOf("offerVisible(") in 0 until ask.indexOf("autoAnswer("))
        // A settings change stops a running countdown.
        assertTrue("main.removeCallbacksAndMessages(AUTO)" in source.substringAfter("fun reconfigured("))
        assertTrue("CallAnswering.reconfigured(" in sources.getValue("CallBridge.kt"))
    }

    @Test fun manifestDeclaresStandbyServiceContactsAndAPrivateReceiver() {
        val doc = DocumentBuilderFactory.newInstance().apply { isNamespaceAware = true }
            .newDocumentBuilder().parse(File("src/main/AndroidManifest.xml"))
        val ns = "http://schemas.android.com/apk/res/android"
        fun all(tag: String) = doc.getElementsByTagName(tag).let { nodes -> (0 until nodes.length).map { nodes.item(it) as Element } }
        assertTrue("android.permission.READ_CONTACTS" in all("uses-permission").map { it.getAttributeNS(ns, "name") })
        val service = all("service").single { it.getAttributeNS(ns, "name") == ".calls.CallStandbyService" }
        assertEquals("false", service.getAttributeNS(ns, "exported"))
        assertEquals("specialUse", service.getAttributeNS(ns, "foregroundServiceType"))
        val property = service.getElementsByTagName("property").item(0) as Element
        assertEquals("android.app.PROPERTY_SPECIAL_USE_FGS_SUBTYPE", property.getAttributeNS(ns, "name"))
        assertTrue("microphone" in property.getAttributeNS(ns, "value"))
        val receiver = all("receiver").single { it.getAttributeNS(ns, "name") == ".calls.CallOfferActions" }
        assertEquals("false", receiver.getAttributeNS(ns, "exported"))
        assertEquals(0, receiver.getElementsByTagName("intent-filter").length)
    }

    @Test fun answeringCopyExistsInBothLanguages() {
        fun names(dir: String) = Regex("name=\"(answer_[a-z_]+)\"").findAll(File("src/main/res/$dir/calls.xml").readText()).map { it.groupValues[1] }.toSet()
        assertEquals(names("values"), names("values-en"))
        assertEquals(13, names("values").size)
    }
}
