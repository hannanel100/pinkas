"use server";

import { revalidatePath } from "next/cache";

import {
  addTopic,
  archiveCurriculum,
  createCurriculum,
  duplicateCurriculum,
  reorderTopics,
  updateTopic,
  type NewCurriculum,
  type NewTopic,
  type TopicEdit,
} from "@/lib/data/curricula";

/**
 * Server Actions for the curriculum builder (#22). SDD §13.
 *
 * Each is a public endpoint: anyone can post any arguments to it. The session
 * check, the input parsing and the tenant scoping are therefore all in
 * `lib/data/curricula.ts`, which treats its input as unknown; these only pass
 * it on and refresh the page after a write. Reads are not actions — the page
 * calls `listCurricula` / `getCurriculum` while rendering.
 */

async function refreshed<R extends { readonly ok: boolean }>(write: Promise<R>): Promise<R> {
  const result = await write;
  if (result.ok) revalidatePath("/curricula");
  return result;
}

export async function createCurriculumAction(input: NewCurriculum) {
  return refreshed(createCurriculum(input));
}

export async function duplicateCurriculumAction(input: { curriculumId: string; name: string }) {
  return refreshed(duplicateCurriculum(input));
}

export async function archiveCurriculumAction(curriculumId: string) {
  return refreshed(archiveCurriculum(curriculumId));
}

export async function addTopicAction(input: NewTopic) {
  return refreshed(addTopic(input));
}

export async function updateTopicAction(input: TopicEdit) {
  return refreshed(updateTopic(input));
}

/** Takes the whole ordered list, never a single move. */
export async function reorderTopicsAction(input: { curriculumId: string; topicIds: string[] }) {
  return refreshed(reorderTopics(input));
}
