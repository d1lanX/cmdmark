import { afterEach, beforeEach, describe, expect, test } from 'bun:test';
import { mkdir, mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { RpcClient } from '@cmdmark/protocol/client';
import { CommandStore, DaemonSocketServer, ProcessSupervisor } from '@cmdmark/daemon';
import type { CommandRecord } from '@cmdmark/protocol';

const cliEntry = resolve('packages/cli/src/main.ts');

describe('cmdmark command selection', () => {
	let directory: string;
	let runtimeDirectory: string;
	let stateDirectory: string;
	let store: CommandStore;
	let supervisor: ProcessSupervisor;
	let server: DaemonSocketServer;
	let client: RpcClient;

	beforeEach(async () => {
		directory = await mkdtemp(join(tmpdir(), 'cmdmark-select-'));
		runtimeDirectory = join(directory, 'runtime');
		stateDirectory = join(directory, 'state');
		await mkdir(runtimeDirectory, { mode: 0o700 });
		store = new CommandStore(join(directory, 'cmdmark.sqlite'));
		supervisor = new ProcessSupervisor({ store, logDirectory: join(directory, 'logs') });
		server = new DaemonSocketServer({
			store,
			supervisor,
			socketPath: join(runtimeDirectory, 'cmdmark.sock')
		});
		await server.start();
		client = new RpcClient({ socketPath: server.socketPath });
		await client.connect();
	});

	afterEach(async () => {
		client.close();
		await server.close();
		await supervisor.shutdown();
		store.close();
		await rm(directory, { recursive: true, force: true });
	});

	test('runs a saved command by name', async () => {
		const bookmark = await createBookmark('Echo marker', 'printf "RUN_OUTPUT\\n"');
		const cli = spawnCli(['run', 'Echo']);
		const [stdout, stderr, exitCode] = await Promise.all([
			new Response(cli.stdout).text(),
			new Response(cli.stderr).text(),
			cli.exited
		]);

		expect(exitCode).toBe(0);
		expect(stderr).toContain('Echo marker');
		const runId = stdout.trim();
		expect(runId).not.toBe('');

		const run = await waitFor(async () => {
			const { run } = await client.request('runs.get', { runId });
			return run && run.endedAt !== null ? run : undefined;
		}, 'named run did not finish');
		expect(run.commandId).toBe(bookmark.id);

		const logs = await client.request('runs.logs', { runId });
		expect(Buffer.from(logs.dataBase64, 'base64').toString()).toContain('RUN_OUTPUT');
	});

	test('still runs by id', async () => {
		const bookmark = await createBookmark('By id', 'printf "ID_OUTPUT\\n"');
		const cli = spawnCli(['run', bookmark.id]);
		const stdout = await new Response(cli.stdout).text();
		expect(await cli.exited).toBe(0);
		const runId = stdout.trim();

		await waitFor(async () => {
			const { run } = await client.request('runs.get', { runId });
			return run && run.commandId === bookmark.id && run.endedAt !== null ? run : undefined;
		}, 'id run did not finish');
	});

	test('lists candidates instead of running an ambiguous query', async () => {
		const first = await createBookmark('Docker up', 'true');
		const second = await createBookmark('Docker down', 'true');
		const cli = spawnCli(['run', 'Docker']);
		const [stdout, stderr, exitCode] = await Promise.all([
			new Response(cli.stdout).text(),
			new Response(cli.stderr).text(),
			cli.exited
		]);

		expect(exitCode).toBe(1);
		expect(stdout).toBe('');
		expect(stderr).toContain('multiple saved commands match "Docker"');
		expect(stderr).toContain(first.id);
		expect(stderr).toContain(second.id);
		expect((await client.request('runs.list', {})).runs).toHaveLength(0);
	});

	test('find --print lists ranked commands without a terminal', async () => {
		const first = await createBookmark('Docker up', 'docker compose up');
		const second = await createBookmark('Docker down', 'docker compose down');
		const cli = spawnCli(['find', '--print', 'Docker']);
		const [stdout, exitCode] = await Promise.all([new Response(cli.stdout).text(), cli.exited]);

		expect(exitCode).toBe(0);
		expect(stdout).toContain(first.id);
		expect(stdout).toContain(second.id);
		expect(stdout).toContain('Docker up');
		expect(stdout).toContain('Docker down');
	});

	test('find --print matches token prefixes in names and commands', async () => {
		const bookmark = await createBookmark('status', 'htop');
		for (const query of ['sta', 'hto']) {
			const cli = spawnCli(['find', '--print', query]);
			const [stdout, exitCode] = await Promise.all([new Response(cli.stdout).text(), cli.exited]);
			expect(exitCode).toBe(0);
			expect(stdout).toContain(bookmark.id);
		}
	});

	test('picks and attaches from the interactive picker', async () => {
		await createBookmark('Picker marker', 'printf "PICKER_OUTPUT\\n"');
		let output = '';
		const decoder = new TextDecoder();
		const cli = Bun.spawn([process.execPath, cliEntry, 'find'], {
			env: cliEnvironment(),
			terminal: {
				cols: 80,
				rows: 24,
				data: (_terminal, chunk) => {
					output += decoder.decode(chunk, { stream: true });
				}
			}
		});

		try {
			await waitFor(() => (output.includes('Picker marker') ? true : undefined), 'picker did not draw the bookmark');
			cli.terminal!.write('\r');
			expect(await withTimeout(cli.exited, 5000, 'picker run did not exit')).toBe(0);
			await waitFor(() => (output.includes('PICKER_OUTPUT') ? true : undefined), 'picker run produced no output');
		} finally {
			if (cli.terminal && !cli.terminal.closed) cli.terminal.close();
		}
	});

	async function createBookmark(name: string, command: string): Promise<CommandRecord> {
		const result = await client.request('commands.create', {
			command: { name, command, shell: '/bin/sh' }
		});
		return result.command;
	}

	function spawnCli(args: string[]) {
		return Bun.spawn([process.execPath, cliEntry, ...args], {
			stdin: 'ignore',
			stdout: 'pipe',
			stderr: 'pipe',
			env: cliEnvironment()
		});
	}

	function cliEnvironment(): Record<string, string | undefined> {
		return {
			...process.env,
			XDG_RUNTIME_DIR: runtimeDirectory,
			XDG_STATE_HOME: stateDirectory
		};
	}
});

async function waitFor<T>(
	read: () => T | undefined | Promise<T | undefined>,
	message: string,
	timeout = 5000
): Promise<T> {
	const deadline = Date.now() + timeout;
	while (Date.now() < deadline) {
		const value = await read();
		if (value !== undefined) return value;
		await Bun.sleep(20);
	}
	throw new Error(message);
}

async function withTimeout<T>(promise: Promise<T>, timeout: number, message: string): Promise<T> {
	let timer: ReturnType<typeof setTimeout> | undefined;
	try {
		return await Promise.race([
			promise,
			new Promise<T>((_resolve, reject) => {
				timer = setTimeout(() => reject(new Error(message)), timeout);
			})
		]);
	} finally {
		if (timer !== undefined) clearTimeout(timer);
	}
}
