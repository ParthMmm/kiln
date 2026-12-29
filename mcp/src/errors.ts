export class ToolError extends Error {
  readonly kind: string;
  readonly suggestions: readonly string[] | undefined;

  constructor(kind: string, message: string, suggestions?: readonly string[]) {
    super(message);
    this.kind = kind;
    this.suggestions = suggestions;
  }
}

const distance = (a: string, b: string): number => {
  const row = Array.from({ length: b.length + 1 }, (_, i) => i);
  for (let i = 1; i <= a.length; i += 1) {
    let diagonal = row[0]!;
    row[0] = i;
    for (let j = 1; j <= b.length; j += 1) {
      const above = row[j]!;
      row[j] = a[i - 1] === b[j - 1] ? diagonal : 1 + Math.min(diagonal, above, row[j - 1]!);
      diagonal = above;
    }
  }
  return row[b.length]!;
};

export const suggestNames = (input: string, candidates: readonly string[], limit = 3): string[] => {
  const needle = input.toLowerCase();
  return candidates
    .map((name) => ({ name, score: distance(needle, name.toLowerCase()) }))
    .sort((a, b) => a.score - b.score || a.name.localeCompare(b.name))
    .slice(0, limit)
    .map((entry) => entry.name);
};
