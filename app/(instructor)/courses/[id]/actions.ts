"use server";

import { revalidatePath } from "next/cache";

import { completeCourse, reopenCourse, type CompleteCourseResult } from "@/lib/data/courses";

/**
 * Completing and reopening a course (G2). A Server Action is a public endpoint
 * whatever the types say; `lib/data/courses.ts` authenticates the caller,
 * validates every argument at runtime and writes the access log.
 *
 * Either one moves a bride between lists and changes Today, so the whole
 * client-side cache is dropped rather than a list of routes that would go stale.
 */

/**
 * `{ ok: false, outstandingSessions }` means nothing changed and she must be
 * asked: call again with that number as `acknowledgedOutstanding` once she agrees.
 */
export async function completeCourseAction(
  courseId: string,
  acknowledgedOutstanding?: number,
): Promise<CompleteCourseResult> {
  const result = await completeCourse(courseId, { acknowledgedOutstanding });
  if (result.ok) revalidatePath("/", "layout");
  return result;
}

export async function reopenCourseAction(courseId: string): Promise<{ readonly ok: boolean }> {
  const { ok } = await reopenCourse(courseId);
  if (ok) revalidatePath("/", "layout");
  return { ok };
}
