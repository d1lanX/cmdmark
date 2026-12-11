import type { CommandRecord, SearchHit } from '@cmdmark/protocol';

/**
 * A fuzzy hit is only run without asking when it is the only result and scores
 * at least this high. Exact IDs and exact names are always trusted.
 */
export const STRONG_MATCH_SCORE = 0.6;

export type CommandResolution =
	| { kind: 'match'; command: CommandRecord }
	| { kind: 'ambiguous'; hits: SearchHit[] }
	| { kind: 'none' };

export function resolveCommandQuery(
	query: string,
	hits: SearchHit[],
	byId: CommandRecord | null = null
): CommandResolution {
	if (byId) return { kind: 'match', command: byId };

	const normalized = normalizeName(query);
	const exact = hits.filter((hit) => normalizeName(hit.command.name) === normalized);
	if (exact.length === 1) return { kind: 'match', command: exact[0]!.command };
	if (exact.length > 1) return { kind: 'ambiguous', hits: exact };

	const only = hits[0];
	if (hits.length === 1 && only && only.score >= STRONG_MATCH_SCORE) {
		return { kind: 'match', command: only.command };
	}

	return hits.length === 0 ? { kind: 'none' } : { kind: 'ambiguous', hits };
}

function normalizeName(value: string): string {
	return value.normalize('NFKD').replace(/[\u0300-\u036f]/g, '').trim().toLocaleLowerCase();
}
