import { describe, expect, test } from 'bun:test';
import type { CommandRecord } from '@cmdmark/protocol';
import { parseKeys, renderPicker, truncateToWidth } from '../src/picker.ts';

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

describe('parseKeys', () => {
	test('splits printable input, backspace and enter', () => {
		expect(parseKeys('bun\x7f\r')).toEqual({
			keys: [{ type: 'text', text: 'bun' }, { type: 'backspace' }, { type: 'enter' }],
			rest: ''
		});
	});

	test('parses arrow sequences in both encodings', () => {
		expect(parseKeys('\x1b[A\x1bOB').keys).toEqual([{ type: 'up' }, { type: 'down' }]);
	});

	test('parses navigation and control keys', () => {
		expect(parseKeys('\x1b[5~\x1b[6~\x10\x0e').keys).toEqual([
			{ type: 'pageup' },
			{ type: 'pagedown' },
			{ type: 'up' },
			{ type: 'down' }
		]);
	});

	test('holds an incomplete escape sequence until more bytes arrive', () => {
		expect(parseKeys('\x1b')).toEqual({ keys: [], rest: '\x1b' });
		expect(parseKeys('\x1b[')).toEqual({ keys: [], rest: '\x1b[' });
	});

	test('treats an unknown escape sequence as one key', () => {
		expect(parseKeys('\x1b[Zok').keys).toEqual([{ type: 'unknown' }, { type: 'text', text: 'ok' }]);
	});

	test('maps ctrl-r and ctrl-c', () => {
		expect(parseKeys('\x12\x03').keys).toEqual([{ type: 'background' }, { type: 'cancel' }]);
	});
});

describe('truncateToWidth', () => {
	test('keeps text that fits', () => {
		expect(truncateToWidth('bun test', 20)).toBe('bun test');
	});

	test('adds an ellipsis when cutting', () => {
		expect(truncateToWidth('abcdef', 4)).toBe('abc…');
	});

	test('respects wide characters', () => {
		const result = truncateToWidth('漢字漢', 4);
		expect(Bun.stringWidth(result)).toBeLessThanOrEqual(4);
	});

	test('returns an empty string for zero width', () => {
		expect(truncateToWidth('anything', 0)).toBe('');
	});
});

describe('renderPicker', () => {
	test('draws exactly the terminal height', () => {
		const output = renderPicker({
			query: 'bun',
			hits: [bookmark({ id: 'a', name: 'Bun test', command: 'bun test' })],
			selected: 0,
			columns: 40,
			rows: 6
		});
		expect(output.split('\r\n')).toHaveLength(6);
		expect(output).toContain('cmdmark › bun▏');
		expect(output).toContain('Bun test');
		expect(output).toContain('1/1');
	});

	test('highlights the selected row', () => {
		const output = renderPicker({
			query: '',
			hits: [bookmark({ id: 'a', name: 'First' }), bookmark({ id: 'b', name: 'Second' })],
			selected: 1,
			columns: 40,
			rows: 6
		});
		expect(output.match(/\x1b\[7m/g)).toHaveLength(1);
		expect(output).toContain('2/2');
	});

	test('clamps an out-of-range selection', () => {
		const output = renderPicker({
			query: '',
			hits: [bookmark({ id: 'a', name: 'Only' })],
			selected: 99,
			columns: 40,
			rows: 6
		});
		expect(output).toContain('\x1b[7m');
		expect(output).not.toContain('Second');
	});

	test('shows an empty state and an add hint', () => {
		const output = renderPicker({ query: '', hits: [], selected: 0, columns: 60, rows: 5 });
		expect(output).toContain('No saved commands yet.');
		expect(output).toContain('cmdmark add <name> -- <command>');
	});

	test('shows no-match state for a query', () => {
		const output = renderPicker({ query: 'nope', hits: [], selected: 0, columns: 60, rows: 5 });
		expect(output).toContain('No matching commands.');
		expect(output).toContain('Esc cancel');
	});

	test('shows a searching state before the first result', () => {
		const output = renderPicker({ query: '', hits: [], selected: 0, columns: 60, rows: 5, loading: true });
		expect(output).toContain('Searching…');
		expect(output).not.toContain('No saved commands yet.');
	});

	test('renders a status message in the footer', () => {
		const output = renderPicker({
			query: '',
			hits: [bookmark({ id: 'a', name: 'Only' })],
			selected: 0,
			columns: 60,
			rows: 5,
			message: 'daemon connection closed'
		});
		expect(output).toContain('daemon connection closed');
	});
});
