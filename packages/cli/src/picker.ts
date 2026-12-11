import { StringDecoder } from 'node:string_decoder';
import type { CommandRecord } from '@cmdmark/protocol';
import type { RpcClient } from '@cmdmark/protocol/client';

export type PickerMode = 'attach' | 'background';

export interface PickerSelection {
	command: CommandRecord;
	mode: PickerMode;
}

export interface PickerView {
	query: string;
	hits: CommandRecord[];
	selected: number;
	columns: number;
	rows: number;
	message?: string;
	loading?: boolean;
}

export type PickerKey =
	| { type: 'text'; text: string }
	| { type: 'backspace' }
	| { type: 'delete-word' }
	| { type: 'clear' }
	| { type: 'up' }
	| { type: 'down' }
	| { type: 'pageup' }
	| { type: 'pagedown' }
	| { type: 'home' }
	| { type: 'end' }
	| { type: 'enter' }
	| { type: 'background' }
	| { type: 'escape' }
	| { type: 'cancel' }
	| { type: 'unknown' };

const ENTER_ALT_SCREEN = '\x1b[?1049h';
const LEAVE_ALT_SCREEN = '\x1b[?1049l';
const HIDE_CURSOR = '\x1b[?25l';
const SHOW_CURSOR = '\x1b[?25h';
const REVERSE = '\x1b[7m';
const RESET = '\x1b[0m';
const ESCAPE_TIMEOUT_MS = 50;

const CONTROL_KEYS: Record<number, PickerKey> = {
	3: { type: 'cancel' },
	14: { type: 'down' },
	16: { type: 'up' },
	18: { type: 'background' },
	21: { type: 'clear' },
	23: { type: 'delete-word' }
};

const SEQUENCE_KEYS: Array<[string, PickerKey]> = [
	['\x1b[A', { type: 'up' }],
	['\x1b[B', { type: 'down' }],
	['\x1b[C', { type: 'unknown' }],
	['\x1b[D', { type: 'unknown' }],
	['\x1bOA', { type: 'up' }],
	['\x1bOB', { type: 'down' }],
	['\x1bOC', { type: 'unknown' }],
	['\x1bOD', { type: 'unknown' }],
	['\x1b[5~', { type: 'pageup' }],
	['\x1b[6~', { type: 'pagedown' }],
	['\x1b[H', { type: 'home' }],
	['\x1b[F', { type: 'end' }],
	['\x1bOH', { type: 'home' }],
	['\x1bOF', { type: 'end' }],
	['\x1b[1~', { type: 'home' }],
	['\x1b[4~', { type: 'end' }],
	['\x1b[3~', { type: 'unknown' }]
];

export function parseKeys(input: string): { keys: PickerKey[]; rest: string } {
	const keys: PickerKey[] = [];
	let index = 0;

	while (index < input.length) {
		const char = input[index]!;

		if (char === '\x1b') {
			const rest = input.slice(index);
			const sequence = SEQUENCE_KEYS.find(([candidate]) => rest.startsWith(candidate));
			if (sequence) {
				keys.push(sequence[1]);
				index += sequence[0].length;
				continue;
			}
			if (rest.length === 1) break;

			const second = rest[1]!;
			if (second === '[' || second === 'O') {
				let end = 2;
				while (end < rest.length) {
					const code = rest.charCodeAt(end);
					if (code >= 0x40 && code <= 0x7e) break;
					end++;
				}
				if (end >= rest.length) break;
				keys.push({ type: 'unknown' });
				index += end + 1;
				continue;
			}

			keys.push({ type: 'escape' });
			index++;
			continue;
		}

		const code = input.charCodeAt(index);
		if (char === '\r' || char === '\n') {
			keys.push({ type: 'enter' });
			index++;
			continue;
		}
		if (char === '\x7f' || char === '\x08') {
			keys.push({ type: 'backspace' });
			index++;
			continue;
		}
		if (code > 0 && code < 0x20) {
			keys.push(CONTROL_KEYS[code] ?? { type: 'unknown' });
			index++;
			continue;
		}

		let end = index;
		while (end < input.length) {
			const next = input.charCodeAt(end);
			if (next < 0x20 || next === 0x7f || input[end] === '\x1b') break;
			end++;
		}
		if (end === index) {
			keys.push({ type: 'unknown' });
			index++;
			continue;
		}
		keys.push({ type: 'text', text: input.slice(index, end) });
		index = end;
	}

	return { keys, rest: input.slice(index) };
}

export function truncateToWidth(value: string, width: number): string {
	if (width <= 0) return '';
	if (Bun.stringWidth(value) <= width) return value;
	let result = '';
	let used = 0;
	for (const char of value) {
		const charWidth = Bun.stringWidth(char);
		if (used + charWidth > width - 1) break;
		result += char;
		used += charWidth;
	}
	return `${result}…`;
}

export function renderPicker(view: PickerView): string {
	const columns = Math.max(20, view.columns || 80);
	const rows = Math.max(3, view.rows || 24);
	const listRows = rows - 2;
	const hits = view.hits;
	const selected = clamp(view.selected, 0, Math.max(0, hits.length - 1));
	const start = clamp(selected - Math.floor(listRows / 2), 0, Math.max(0, hits.length - listRows));
	const visible = hits.slice(start, start + listRows);
	const lines: string[] = [pad(`cmdmark › ${view.query}▏`, columns)];

	if (visible.length === 0) {
		lines.push(
			view.loading ? '  Searching…' : view.query ? '  No matching commands.' : '  No saved commands yet.'
		);
	} else {
		for (let index = 0; index < visible.length; index++) {
			const line = formatHit(visible[index]!);
			lines.push(index + start === selected ? `${REVERSE}${pad(line, columns)}${RESET}` : line);
		}
	}

	while (lines.length < rows - 1) lines.push('');
	lines.push(pad(view.message ?? footer(view, selected), columns));

	return `\x1b[H${lines.map((line) => `${line}\x1b[K`).join('\r\n')}\x1b[J`;
}

function formatHit(command: CommandRecord): string {
	const star = command.favorite ? '★' : ' ';
	const name = `${star} ${command.name}`;
	return `${name}  ${command.command}`;
}

function footer(view: PickerView, selected: number): string {
	if (view.loading) return 'Esc cancel';
	if (view.hits.length === 0) {
		return view.query ? 'Esc cancel' : 'cmdmark add <name> -- <command>';
	}
	return `${selected + 1}/${view.hits.length} · ↑↓ move · Enter run · Ctrl-R background · Esc cancel`;
}

function pad(value: string, width: number): string {
	const truncated = truncateToWidth(value, width);
	return truncated + ' '.repeat(Math.max(0, width - Bun.stringWidth(truncated)));
}

function clamp(value: number, minimum: number, maximum: number): number {
	return Math.min(Math.max(value, minimum), maximum);
}

/**
 * Runs the interactive fuzzy picker until the user selects a command or
 * cancels. The terminal is restored before this resolves, so callers can
 * prompt for template values or attach to the started run.
 */
export async function pickCommand(client: RpcClient, initialQuery = ''): Promise<PickerSelection | null> {
	if (!process.stdin.isTTY || !process.stdout.isTTY || typeof process.stdin.setRawMode !== 'function') {
		throw new Error('the interactive picker requires a terminal; use cmdmark find --print');
	}

	let query = initialQuery;
	let hits: CommandRecord[] = [];
	let selected = 0;
	let message: string | undefined;
	let resultsQuery: string | null = null;
	let loading = true;
	let closed = false;
	let selection: PickerSelection | null = null;
	let searchSequence = 0;
	let resolveDone!: () => void;
	const done = new Promise<void>((resolve) => (resolveDone = resolve));
	const decoder = new StringDecoder('utf8');
	const previousRawMode = process.stdin.isRaw;
	let pending = '';
	let escapeTimer: ReturnType<typeof setTimeout> | undefined;

	const columns = () => process.stdout.columns || 80;
	const rows = () => process.stdout.rows || 24;

	const draw = () => {
		if (closed) return;
		process.stdout.write(
			renderPicker({ query, hits, selected, columns: columns(), rows: rows(), message, loading })
		);
	};

	const refresh = async () => {
		const sequence = ++searchSequence;
		loading = true;
		try {
			const result = await client.request('commands.search', { query });
			if (closed || sequence !== searchSequence) return;
			hits = result.hits.map((hit) => hit.command);
			selected = clamp(selected, 0, Math.max(0, hits.length - 1));
			resultsQuery = query;
			loading = false;
			message = undefined;
			draw();
		} catch (error) {
			if (closed || sequence !== searchSequence) return;
			loading = false;
			message = error instanceof Error ? error.message : String(error);
			draw();
		}
	};

	const choose = (mode: PickerMode) => {
		if (resultsQuery !== query) return;
		const command = hits[selected];
		if (!command) return;
		selection = { command, mode };
		closed = true;
		resolveDone();
	};

	const removeLastCharacter = () => {
		const characters = [...query];
		characters.pop();
		query = characters.join('');
	};

	const removeLastWord = () => {
		query = query.replace(/\s*\S+\s*$/, '');
	};

	const move = (delta: number) => {
		selected = clamp(selected + delta, 0, Math.max(0, hits.length - 1));
		draw();
	};

	const handleKey = (key: PickerKey) => {
		if (closed) return;
		switch (key.type) {
			case 'text':
				query += key.text;
				selected = 0;
				void refresh();
				return;
			case 'backspace':
				removeLastCharacter();
				selected = 0;
				void refresh();
				return;
			case 'delete-word':
				removeLastWord();
				selected = 0;
				void refresh();
				return;
			case 'clear':
				query = '';
				selected = 0;
				void refresh();
				return;
			case 'up':
				move(-1);
				return;
			case 'down':
				move(1);
				return;
			case 'pageup':
				move(-(rows() - 2));
				return;
			case 'pagedown':
				move(rows() - 2);
				return;
			case 'home':
				selected = 0;
				draw();
				return;
			case 'end':
				selected = Math.max(0, hits.length - 1);
				draw();
				return;
			case 'enter':
				choose('attach');
				return;
			case 'background':
				choose('background');
				return;
			case 'escape':
			case 'cancel':
				closed = true;
				resolveDone();
				return;
			case 'unknown':
				return;
		}
	};

	const onData = (chunk: Buffer | string) => {
		if (closed) return;
		pending += decoder.write(Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk));
		const parsed = parseKeys(pending);
		pending = parsed.rest;
		if (escapeTimer !== undefined) {
			clearTimeout(escapeTimer);
			escapeTimer = undefined;
		}
		for (const key of parsed.keys) {
			handleKey(key);
			if (closed) return;
		}
		if (pending.startsWith('\x1b')) {
			escapeTimer = setTimeout(() => {
				escapeTimer = undefined;
				if (closed || !pending) return;
				pending = '';
				handleKey({ type: 'escape' });
			}, ESCAPE_TIMEOUT_MS);
		}
	};

	const onResize = () => draw();
	const onInterrupt = () => {
		closed = true;
		resolveDone();
	};

	const cleanup = () => {
		process.stdin.off('data', onData);
		process.stdout.off('resize', onResize);
		process.off('SIGWINCH', onResize);
		process.off('SIGINT', onInterrupt);
		if (escapeTimer !== undefined) clearTimeout(escapeTimer);
		process.stdin.setRawMode(previousRawMode);
		process.stdin.pause();
		process.stdout.write(`${SHOW_CURSOR}${LEAVE_ALT_SCREEN}`);
	};

	process.stdout.write(`${ENTER_ALT_SCREEN}${HIDE_CURSOR}`);
	process.stdin.setRawMode(true);
	process.stdin.resume();
	process.stdin.on('data', onData);
	process.stdout.on('resize', onResize);
	process.on('SIGWINCH', onResize);
	process.on('SIGINT', onInterrupt);

	try {
		draw();
		void refresh();
		await done;
		return selection;
	} finally {
		closed = true;
		cleanup();
	}
}
