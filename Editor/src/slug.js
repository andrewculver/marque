/// The anchor that sites give a heading, the way GitHub does it: lower case,
/// punctuation dropped, spaces turned into hyphens.
export function slugify(text) {
  return String(text)
    .trim()
    .toLowerCase()
    .replace(/[^\p{L}\p{N}\p{M}\s_-]/gu, '')
    .replace(/\s+/g, '-')
}
