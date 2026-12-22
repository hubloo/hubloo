/**
 * The characters of a folder that would end the rule early, or that no pattern of Claude Code matches
 * as written: parentheses, a backslash, a space that ends a name.
 */
const unspeakable = /[\\()]|\s(?=\/|$)/g;

/** The characters a pattern takes for its own, which a backslash gives back. */
const special = /[*[\]]/g;

/**
 * editsUnder returns the permission rule of Claude Code that names every edit of a file under a folder,
 * by its absolute path. A rule of Edit holds for all the tools that write files, Write and NotebookEdit
 * included, while one of Write with a path matches nothing; a path starts with a second slash, or
 * it would be read from the folder of the session. The path is a pattern of gitignore, in which "?"
 * stands for any one character: it takes the place of those that cannot be written, so that the rule
 * never misses the folder, and at worst holds for one of nearly the same name too.
 */
export function editsUnder(folder: string): string {
  const pattern = folder
    .replaceAll(unspeakable, '?')
    .replaceAll(special, (character) => `\\${character}`);
  return `Edit(/${pattern}/**)`;
}
