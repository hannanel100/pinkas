import type { HebrewDate } from "@/lib/domain/hebrew-calendar";

/**
 * A Hebrew calendar date in Hebrew letters: "כ״ב באב". The conversion belongs
 * to `lib/domain/hebrew-calendar.ts`; only the words are here (SDD §8.3).
 *
 * The type import is deliberate: this module must not pull `@hebcal/core` into
 * whatever bundle imports the catalog.
 */

const ONES = ["", "א", "ב", "ג", "ד", "ה", "ו", "ז", "ח", "ט"] as const;
const TENS = ["", "י", "כ", "ל"] as const;

/** A day of the month in letters: 1 → א׳, 15 → ט״ו, 22 → כ״ב, 30 → ל׳. */
export function hebrewDayOfMonth(day: number): string {
  if (!Number.isInteger(day) || day < 1 || day > 30) {
    throw new RangeError(`Not a day of a Hebrew month: ${day}`);
  }
  // 15 and 16 are written 9+6 and 9+7, never 10+5 and 10+6.
  if (day === 15) return "ט״ו";
  if (day === 16) return "ט״ז";
  const letters = `${TENS[Math.floor(day / 10)]}${ONES[day % 10]}`;
  return letters.length === 1 ? `${letters}׳` : `${letters[0]}״${letters[1]}`;
}

/** Index = `HebrewDate.month`: 1 = Nisan … 7 = Tishrei … 13 = Adar II. */
const MONTHS = [
  "",
  "ניסן",
  "אייר",
  "סיוון",
  "תמוז",
  "אב",
  "אלול",
  "תשרי",
  "חשוון",
  "כסלו",
  "טבת",
  "שבט",
  "אדר",
  "אדר ב׳",
] as const;

export function hebrewDayAndMonth(date: Pick<HebrewDate, "day" | "month" | "isLeapYear">): string {
  const month = date.month === 12 && date.isLeapYear ? "אדר א׳" : MONTHS[date.month];
  if (!month) throw new RangeError(`Not a Hebrew month: ${date.month}`);
  return `${hebrewDayOfMonth(date.day)} ב${month}`;
}

/** Index = `dayOfWeek()`: 0 = Sunday … 6 = Saturday. */
const WEEKDAYS = ["יום א׳", "יום ב׳", "יום ג׳", "יום ד׳", "יום ה׳", "יום ו׳", "שבת"] as const;

export function hebrewWeekday(dayOfWeek: number): string {
  const name = WEEKDAYS[dayOfWeek];
  if (!name) throw new RangeError(`Not a day of the week: ${dayOfWeek}`);
  return name;
}
