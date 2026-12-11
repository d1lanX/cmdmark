import { describe, expect, test } from 'bun:test';
import { toFtsQuery } from '../src/search.ts';

describe('toFtsQuery', () => {
	test('makes every term a prefix query', () => {
		expect(toFtsQuery('sta hto')).toBe('"sta"* OR "hto"*');
	});

	test('strips punctuation and keeps words and hyphens', () => {
		expect(toFtsQuery('  bun run "build"  ')).toBe('"bun"* OR "run"* OR "build"*');
		expect(toFtsQuery('pull-request')).toBe('"pull-request"*');
	});

	test('returns an empty query when there are no terms', () => {
		expect(toFtsQuery('!!!')).toBe('');
	});
});
