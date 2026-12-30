package app.omniroute.santiago

import java.time.LocalDate
import java.time.format.DateTimeParseException
import kante.v1.Meta

/** Timetable dates are Swiss calendar days, never midnight in the phone's timezone. */
internal data class TimetableWindow(val first: LocalDate?, val last: LocalDate?) {
    operator fun contains(day: LocalDate) = (first == null || day >= first) && (last == null || day <= last)

    companion object {
        val unknown = TimetableWindow(null, null)

        fun parse(meta: Meta): TimetableWindow {
            fun day(raw: String) =
                try {
                    LocalDate.parse(raw).takeIf { it.year in 1970..2038 }
                } catch (_: DateTimeParseException) {
                    null
                }
            val first = day(meta.validFrom)
            val last = day(meta.validTo)
            return if (first != null && last != null && first > last) unknown else TimetableWindow(first, last)
        }
    }
}
