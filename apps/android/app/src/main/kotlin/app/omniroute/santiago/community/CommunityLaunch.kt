package app.omniroute.santiago.community

/**
 * What the next community sheet should open on, asked by someone outside it (the search's "Language courses" category).
 * Held in memory only, taken once by the sheet that opens next, and never saved: the person's own filters stay as they
 * were, the way the web's category leaves them (events/index.ts languageCourses).
 */
internal object CommunityLaunch {
    @Volatile private var languageCourses = false

    /** The next events sheet shows every language course still on, whatever the switches say. */
    fun openLanguageCourses() {
        languageCourses = true
    }

    /** Taken by the events sheet as it opens: true once after [openLanguageCourses]. */
    fun takeLanguageCourses(): Boolean = languageCourses.also { languageCourses = false }

    fun clear() {
        languageCourses = false
    }
}

/** The filters the sheet uses: the saved ones, with the language courses shown while the category is open. */
internal fun effectiveFilters(saved: EventFilters, languageCategory: Boolean, query: String): EventFilters =
    if (languageCategory || EventRules.isLanguageQuery(query)) saved.copy(languageCourses = true) else saved

/**
 * A change made in the sheet while the language-courses category is open (not saved: [effectiveFilters]). Returns the
 * filters to save and whether the category stays open. Taking the "Language courses" chip off leaves the category; any
 * other change is saved with the saved filters' own language-courses choice.
 */
internal fun changeWhileCategory(
    saved: EventFilters,
    next: EventFilters,
    languageCategory: Boolean,
): Pair<EventFilters, Boolean> =
    when {
        !languageCategory -> next to false
        !next.languageCourses -> next.copy(languageCourses = false) to false
        else -> next.copy(languageCourses = saved.languageCourses) to true
    }
