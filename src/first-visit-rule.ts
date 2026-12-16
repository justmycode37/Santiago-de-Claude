// Who is new and who has used the app before: the rule the <head>'s first-visit script (src/inline/first-visit.ts) and
// the add-on host (extensions/runtime.ts) both follow, kept apart from them so Node tests it as it is
// (tools/test_lean.mts). It reads storage only through `read`, imports nothing but the key names, and touches no page.
import { EXTENSIONS, ONBOARDING, USED_BEFORE } from './storage-names.ts';

/** Reads a raw localStorage value: null when it is not kept. */
export type Reader = (key: string) => string | null;

/** Any of the settings, language, location or theme is kept: the device has used the app before. */
export const usedBefore = (read: Reader): boolean => USED_BEFORE.some((k) => read(k) !== null);

/** The add-ons a device has are already decided (kept in `app-extensions`): whatever they are stay exactly as they are. */
export const extensionsDecided = (read: Reader): boolean => read(EXTENSIONS) !== null;

/** A device that keeps its add-ons whole when the add-on host starts for the first time without having kept any:
 *  one from before the add-ons (it had the features they were, and loses none), recognised by the introduction
 *  marked done or by anything the app kept. A device that is new in this version never gets here: the <head> keeps
 *  its empty choice at its first visit (firstVisit), so that the introduction ending before the add-ons start (it
 *  sets `onboarding` to `done`) cannot make it look like one that used the app before. */
export function hadFeaturesBefore(read: Reader): boolean {
  return !extensionsDecided(read) && (read(ONBOARDING) === 'done' || usedBefore(read));
}

/** What the first-visit script does for this load. */
export interface FirstVisit {
  /** Show the introduction. */
  show: boolean;
  /** Keep this as `onboarding` (null: leave it). */
  onboarding: 'started' | 'done' | null;
  /** A new device: keep "no add-ons" at once, as its own choice (host.ts reads it back and starts none). */
  lean: boolean;
}
/** `flag`: the address's `?intro` (null: none). `skip`: the address is a shared link or a resume, which the
 *  introduction does not stand in front of; a new device that opens one still starts lean (else what that visit keeps,
 *  like the location, would make it look like one from before the add-ons when they start). */
export function firstVisit(read: Reader, flag: string | null, skip: boolean): FirstVisit {
  const none: FirstVisit = { show: false, onboarding: null, lean: false };
  const seen = read(ONBOARDING);
  const decided = extensionsDecided(read);
  // (a device that has not finished the introduction and kept nothing yet is new, also when ?intro asked for it)
  const lean = seen !== 'done' && !usedBefore(read) && !decided;
  if (flag === null && skip) return { ...none, lean };
  if (flag === '0') return { ...none, onboarding: 'done' };
  // a device with its add-ons decided (a shared link opened earlier kept "none") has used the app as well
  const used = usedBefore(read) || decided;
  if (flag !== null || seen === 'started') return { show: true, onboarding: null, lean };
  if (seen) return none;
  return { show: !used, onboarding: used ? 'done' : 'started', lean };
}
