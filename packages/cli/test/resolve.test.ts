import { describe, expect, test } from 'bun:test';
import type { CommandRecord, SearchHit } from '@cmdmark/protocol';
import { resolveCommandQuery } from '../src/resolve.ts';

function bookmark(overrides: Partial<CommandRecord>): CommandRecord {
	return {
		id: 'id',
		name: 'name',
		command: 'true',
		description: '',
		cwd: null,
		env: {},
		shell: '/bin/sh',
		tags: [],
		favorite: false,
		createdAt: 0,
		updatedAt: 0,
		lastUsedAt: null,
		useCount: 0,
		params: [],
		...overrides
	};
}

function hit(name: string, score: number, id = name): SearchHit {
	return { command: bookmark({ id, name }), score };
}

describe('resolveCommandQuery', () => {
	test('uses an exact id without consulting search hits', () => {
		const direct = bookmark({ id: 'abc', name: 'Deploy' });
		const resolution = resolveCommandQuery('abc', [hit('Other', 1)], direct);
		expect(resolution).toEqual({ kind: 'match', command: direct });
	});

	test('matches an exact name case-insensitively', () => {
		const resolution = resolveCommandQuery('deploy prod', [hit('Deploy prod', 0.4), hit('Other', 0.9)]);
		expect(resolution.kind).toBe('match');
		if (resolution.kind === 'match') expect(resolution.command.name).toBe('Deploy prod');
	});

	test('treats duplicate exact names as ambiguous', () => {
		const resolution = resolveCommandQuery('Deploy', [hit('Deploy', 1, 'a'), hit('Deploy', 1, 'b')]);
		expect(resolution.kind).toBe('ambiguous');
	});

	test('runs a single strong fuzzy hit', () => {
		const resolution = resolveCommandQuery('bun', [hit('Bun tests', 0.72)]);
		expect(resolution.kind).toBe('match');
	});

	test('does not run a single weak fuzzy hit', () => {
		const resolution = resolveCommandQuery('bun', [hit('Bun tests', 0.2)]);
		expect(resolution.kind).toBe('ambiguous');
	});

	test('reports multiple matches as ambiguous', () => {
		const resolution = resolveCommandQuery('deploy', [hit('Deploy one', 0.9), hit('Deploy two', 0.8)]);
		expect(resolution.kind).toBe('ambiguous');
	});

	test('reports no matches', () => {
		expect(resolveCommandQuery('missing', [])).toEqual({ kind: 'none' });
	});
});
