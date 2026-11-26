package com.nova.nova_mobile.calls

/**
 * Which numbers the agent may dial. Only plain numbers pass: MMI/USSD codes, pauses and waits
 * would make the network or the phone do something other than ring a person.
 */
object CallNumbers {
    sealed interface Result {
        data class Number(val number: String) : Result
        data class Refused(val code: String) : Result
    }

    /** Emergency numbers are refused here and again by TelephonyManager at the call site. */
    private val EMERGENCY = setOf("110", "119", "120", "122", "112", "911", "999", "000", "108", "118")
    private val SEPARATORS = setOf(' ', '-', '.', '(', ')')
    private val PLAIN = Regex("\\+?[0-9]{3,15}")

    fun dialable(input: String): Result {
        if (input.any { it in "*#,;" || it.isLetter() }) return Result.Refused("special_code")
        val number = input.filterNot { it in SEPARATORS || it.isWhitespace() }
        if (!PLAIN.matches(number)) return Result.Refused("invalid_number")
        if (emergency(number)) return Result.Refused("emergency_number")
        return Result.Number(number)
    }

    internal fun emergency(number: String): Boolean {
        val bare = number.removePrefix("+")
        return bare in EMERGENCY ||
            (number.startsWith("+86") && bare.removePrefix("86") in EMERGENCY) ||
            (number.startsWith("0086") && number.removePrefix("0086") in EMERGENCY)
    }

    /** Keypad digits for an automated menu on the far end. */
    fun dtmfValid(digits: String): Boolean = digits.length in 1..32 && digits.all { it in '0'..'9' || it == '*' || it == '#' }
}
