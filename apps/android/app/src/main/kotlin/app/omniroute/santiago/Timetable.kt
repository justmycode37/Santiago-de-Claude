package app.omniroute.santiago

import app.omniroute.santiago.journeys.sameAs
import app.omniroute.santiago.journeys.swissDate
import java.time.LocalDate
import java.time.format.DateTimeParseException
import kante.v1.Meta
import kante.v1.PlanResponse

/** Timetable dates are Swiss calendar days, never midnight in the phone's timezone. */
internal data class TimetableWindow(val first: LocalDate?, val last: LocalDate?) {
    operator fun contains(day: LocalDate) = (first == null || day >= first) && (last == null || day <= last)

    /** Suppress a paging button only on a confirmed boundary with no genuinely new rides. */
    fun boundary(current: PlanResponse, merged: PlanResponse, earlier: Boolean): LocalDate? {
        val limit = (if (earlier) first else last) ?: return null
        val day =
            (if (earlier) current.journeysList.minOfOrNull { it.dep } else current.journeysList.maxOfOrNull { it.dep })
                ?.let(::swissDate) ?: return null
        if (if (earlier) day > limit else day < limit) return null
        if (merged.journeysList.any { row -> current.journeysList.none { it.sameAs(row) } }) return null
        return limit
    }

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
