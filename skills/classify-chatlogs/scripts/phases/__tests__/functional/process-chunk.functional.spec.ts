// src: scripts/phases/__tests__/functional/process-chunk.functional.spec.ts
// @(#): processChunk の機能テスト
//       runClaude + バッファ返しのフロー（Deno.Command モック）
//
// Copyright (c) 2026- atsushifx <https://github.com/atsushifx>
//
// This software is released under the MIT License.

// cspell:words MoveByAI

// ─── BDD modules
import { assertEquals, assertRejects, assertStrictEquals } from '@std/assert';
import { afterEach, beforeEach, describe, it } from '@std/testing/bdd';

// ─── Test target
import { processChunk } from '../../phase-classify-ai.ts';

// ─── Helpers
// types
import type { ClassifyCache, ProjectDicEntry } from '../../../types/classify.types.ts';
// classes
import type { ChatlogCache } from '../../../../../_cle-libs/classes/ChatlogCache.class.ts';
import { ChatlogEntry } from '../../../../../_cle-libs/classes/ChatlogEntry.class.ts';
import { ChatlogError } from '../../../../../_cle-libs/classes/ChatlogError.class.ts';
// constants
import { DEFAULT_AI_MODEL } from '../../../../../_cle-libs/constants/defaults.constants.ts';
import { FALLBACK_PROJECT } from '../../../constants/classify.constants.ts';
import { CLASSIFY_ACTIONS } from '../../../types/classify.types.ts';

// ─── Internal Helpers
import {
  BaseMockCommand,
  installCommandMock,
  makeClaudeJsonMock,
  makeFailMock,
} from '../../../../../_cle-libs/__tests__/helpers/deno-command-mock.ts';
import { makeLoggerStub } from '../../../../../_cle-libs/__tests__/helpers/logger-stub.ts';
import {
  _makeClassifyChatlogEntry,
  _makeEmptyClassifyCache,
} from '../../../__tests__/_helpers/classify-test-helpers.ts';
// types
import type {
  CommandMockHandle,
  DenoCommandLike,
} from '../../../../../_cle-libs/__tests__/helpers/deno-command-mock.ts';
import type { LoggerStub } from '../../../../../_cle-libs/__tests__/helpers/logger-stub.ts';
import type { AiRunnerProvider, RunAIOptions } from '../../../../../_cle-libs/types/providers.types.ts';

/**
 * 非ゼロ exit かつ stderr に rate limit 文言を含む出力を模倣するモッククラス。
 *
 * `runAI` の `_isRateLimit` 判定（stderr に対する `/rate.?limit|429/i`）を発火させ、
 * `ChatlogError('AiError', 'RateLimit', ...)` を throw させるために使用する。
 * `BaseMockCommand.spawn()` は `output()` のみを呼ぶため、stderr を持つ `makeOutput()` を独自実装する。
 */
class _RateLimitMockCommand extends BaseMockCommand {
  constructor(_cmd: string, _opts: unknown) {
    super();
  }

  protected makeOutput(): Promise<{ success: boolean; code: number; stdout: Uint8Array; stderr: Uint8Array }> {
    return Promise.resolve({
      success: false,
      code: 1,
      stdout: new Uint8Array(),
      stderr: new TextEncoder().encode('rate limit exceeded'),
    });
  }
}

/** `_RateLimitMockCommand` を `DenoCommandLike` として返すファクトリヘルパー。 */
const _makeRateLimitMock = (): DenoCommandLike => _RateLimitMockCommand as unknown as DenoCommandLike;

/** 与えられた例外を必ず reject する `AiRunnerProvider` スタブを返すファクトリヘルパー。 */
const _throwingRunner = (e: unknown): AiRunnerProvider => () => Promise.reject(e);

/** コードフェンスで包まれた空配列応答。T-CL-PC-10-04 で使う。 */
const _FENCED_EMPTY_ARRAY = ['```json', '[]', '```'].join('\n');

/** 与えられた生文字列をそのまま返す `AiRunnerProvider` スタブ。 */
const _rawRunner = (raw: string): AiRunnerProvider => () => Promise.resolve(raw);

/**
 * 呼び出しごとの `options` を `captured` に積み、`respond` の結果を返す `AiRunnerProvider` スタブ。
 *
 * @param captured - 受け取った `options` の蓄積先
 * @param respond - 応答を返す関数。省略時は空配列応答 `'[]'` を返す
 */
const _makeCapturingRunner =
  (
    captured: (RunAIOptions | undefined)[],
    respond: () => Promise<string> = () => Promise.resolve('[]'),
  ): AiRunnerProvider =>
  (_system, _user, options) => {
    captured.push(options);
    return respond();
  };

// ─── Tests

/**
 * `processChunk` の機能テストスイート。
 *
 * AI 呼び出しの成功・失敗・JSON パースエラー・ファイル名不一致を検証する。
 * 戻り値は `ChatlogEntry[]`（副作用なし）。
 *
 * テスト ID 範囲: T-CL-PC-01 〜 T-CL-PC-10
 *
 * @see processChunk
 */
describe('processChunk', () => {
  /**
   * 正常系: AI が有効な分類結果を返す場合のバッファ返し確認。
   */
  describe('When: 正常系', () => {
    let mockHandle: CommandMockHandle;
    let loggerStub: LoggerStub;
    let model: string;
    let cache: ChatlogCache<ClassifyCache>;

    beforeEach(async () => {
      model = DEFAULT_AI_MODEL;
      loggerStub = makeLoggerStub();
      cache = await _makeEmptyClassifyCache();
      const response = JSON.stringify([
        { file: 'a.md', project: 'app1', confidence: 0.9, reason: 'matched' },
      ]);
      mockHandle = installCommandMock(
        makeClaudeJsonMock(response),
      );
    });

    afterEach(() => {
      mockHandle.restore();
      loggerStub.restore();
    });

    it('[Normal] T-CL-PC-01-01: 処理した filePath 一覧が 1 件返される', async () => {
      const metas = [_makeClassifyChatlogEntry('a.md')];
      const projects: ProjectDicEntry = { app1: {}, app2: {}, misc: {} };

      const result = await processChunk(metas, projects, model, cache, new AbortController());

      assertEquals(result, ['/tmp/input/a.md']);
    });

    it('[Normal] T-CL-PC-01-02: classify ログが infoLogs に記録される', async () => {
      const metas = [_makeClassifyChatlogEntry('a.md')];
      const projects: ProjectDicEntry = { app1: {}, app2: {}, misc: {} };

      await processChunk(metas, projects, model, cache, new AbortController());

      assertEquals(
        loggerStub.infoLogs.some((l) => l.includes('classify:')),
        true,
        'classify ログが infoLogs に記録されていない',
      );
    });

    it('[Normal] T-CL-PC-07-01: AI 判定成功 → cache に project/confidence/reason/action が書き込まれる', async () => {
      const metas = [_makeClassifyChatlogEntry('a.md')];
      const projects: ProjectDicEntry = { app1: {}, app2: {}, misc: {} };

      await processChunk(metas, projects, model, cache, new AbortController());

      assertEquals(cache.read('/tmp/input/a.md'), {
        project: 'app1',
        confidence: 0.9,
        reason: 'matched',
        action: CLASSIFY_ACTIONS.MOVEBYAI,
      });
    });
  });

  /**
   * 異常系: AI 実行失敗・JSON パース失敗の場合に action: ERROR エントリが返される。
   */
  describe('When: 異常系', () => {
    let mockHandle: CommandMockHandle;
    let loggerStub: LoggerStub;
    let model: string;
    let cache: ChatlogCache<ClassifyCache>;

    beforeEach(async () => {
      model = DEFAULT_AI_MODEL;
      loggerStub = makeLoggerStub();
      cache = await _makeEmptyClassifyCache();
      mockHandle = installCommandMock(makeFailMock(1));
    });

    afterEach(() => {
      mockHandle.restore();
      loggerStub.restore();
    });

    it('[Error] T-CL-PC-02-01: CLI エラー → 処理した filePath 一覧（2件）が返される', async () => {
      const metas = [_makeClassifyChatlogEntry('a.md'), _makeClassifyChatlogEntry('b.md')];
      const projects: ProjectDicEntry = { app1: {}, misc: {} };

      const result = await processChunk(metas, projects, model, cache, new AbortController());

      assertEquals(result, ['/tmp/input/a.md', '/tmp/input/b.md']);
    });

    it('[Error] T-CL-PC-02-02: warn ログが warnLogs に記録される', async () => {
      const metas = [_makeClassifyChatlogEntry('a.md')];
      const projects: ProjectDicEntry = { app1: {}, misc: {} };

      await processChunk(metas, projects, model, cache, new AbortController());

      assertEquals(
        loggerStub.warnLogs.some((l) => l.includes('AI 実行失敗')),
        true,
        '警告ログが warnLogs に記録されていない',
      );
    });

    it('[Error] T-CL-PC-02-03: CLI エラー → cache に action: ERROR が書き込まれる', async () => {
      const metas = [_makeClassifyChatlogEntry('a.md')];
      const projects: ProjectDicEntry = { app1: {}, misc: {} };

      await processChunk(metas, projects, model, cache, new AbortController());

      assertEquals(cache.read('/tmp/input/a.md').action, CLASSIFY_ACTIONS.ERROR);
    });

    it('[Error] T-CL-PC-03-01: JSON パース失敗 → 処理した filePath 一覧が返される', async () => {
      mockHandle.restore();
      loggerStub.restore();
      loggerStub = makeLoggerStub();
      mockHandle = installCommandMock(
        makeClaudeJsonMock('これはJSONではありません'),
      );

      const metas = [_makeClassifyChatlogEntry('a.md')];
      const projects: ProjectDicEntry = { app1: {}, misc: {} };

      const result = await processChunk(metas, projects, model, cache, new AbortController());

      assertEquals(result, ['/tmp/input/a.md']);
    });

    it('[Error] T-CL-PC-03-02: JSON パース失敗 → warn ログが warnLogs に記録される', async () => {
      mockHandle.restore();
      loggerStub.restore();
      loggerStub = makeLoggerStub();
      mockHandle = installCommandMock(
        makeClaudeJsonMock('これはJSONではありません'),
      );

      const metas = [_makeClassifyChatlogEntry('a.md')];
      const projects: ProjectDicEntry = { app1: {}, misc: {} };

      await processChunk(metas, projects, model, cache, new AbortController());

      assertEquals(
        loggerStub.warnLogs.some((l) => l.includes('JSON パース失敗')),
        true,
        '警告ログが warnLogs に記録されていない',
      );
    });

    it('[Error] T-CL-PC-03-03: JSON パース失敗 → cache に action: ERROR が書き込まれる', async () => {
      mockHandle.restore();
      loggerStub.restore();
      loggerStub = makeLoggerStub();
      mockHandle = installCommandMock(
        makeClaudeJsonMock('これはJSONではありません'),
      );

      const metas = [_makeClassifyChatlogEntry('a.md')];
      const projects: ProjectDicEntry = { app1: {}, misc: {} };

      await processChunk(metas, projects, model, cache, new AbortController());

      assertEquals(cache.read('/tmp/input/a.md').action, CLASSIFY_ACTIONS.ERROR);
    });

    it('[Error] T-CL-PC-08-01: rate limit エラー → 握りつぶさず re-throw される', async () => {
      mockHandle.restore();
      loggerStub.restore();
      loggerStub = makeLoggerStub();
      mockHandle = installCommandMock(_makeRateLimitMock());

      const metas = [_makeClassifyChatlogEntry('a.md')];
      const projects: ProjectDicEntry = { app1: {}, misc: {} };

      const error = await assertRejects(
        () => processChunk(metas, projects, model, cache, new AbortController()),
        ChatlogError,
      );
      assertEquals(error.kind, 'AiError');
      assertEquals(error.subindex, 'RateLimit');
    });

    it('[Error] T-CL-PC-08-02: rate limit エラー → cache には書き込まれない', async () => {
      mockHandle.restore();
      loggerStub.restore();
      loggerStub = makeLoggerStub();
      mockHandle = installCommandMock(_makeRateLimitMock());

      const metas = [_makeClassifyChatlogEntry('a.md')];
      const projects: ProjectDicEntry = { app1: {}, misc: {} };

      await assertRejects(
        () => processChunk(metas, projects, model, cache, new AbortController()),
        ChatlogError,
      );
      assertEquals(cache.read('/tmp/input/a.md'), {});
    });

    it('[Error] T-CL-PC-09-01: 外部 signal が abort 済み → ChatlogError(Aborted/ExternalAbort) を握りつぶさず re-throw する', async () => {
      const metas = [_makeClassifyChatlogEntry('a.md')];
      const projects: ProjectDicEntry = { app1: {}, misc: {} };
      const ctl = new AbortController();
      ctl.abort();

      const error = await assertRejects(
        () => processChunk(metas, projects, model, cache, ctl),
        ChatlogError,
      );
      assertEquals(error.kind, 'Aborted');
      assertEquals(error.subindex, 'ExternalAbort');
    });

    it('[Error] T-CL-PC-09-02: 外部 signal が abort 済み → cache には ERROR が書き込まれない', async () => {
      const metas = [_makeClassifyChatlogEntry('a.md')];
      const projects: ProjectDicEntry = { app1: {}, misc: {} };
      const ctl = new AbortController();
      ctl.abort();

      await assertRejects(
        () => processChunk(metas, projects, model, cache, ctl),
        ChatlogError,
      );
      assertEquals(cache.read('/tmp/input/a.md'), {});
    });

    it('[Error] T-CL-PC-10-01: 空配列応答 → チャンク全件が action: ERROR かつ project 未設定（misc へ分類しない）', async () => {
      const metas = [_makeClassifyChatlogEntry('a.md'), _makeClassifyChatlogEntry('b.md')];
      const projects: ProjectDicEntry = { app1: {}, misc: {} };

      await processChunk(metas, projects, model, cache, new AbortController(), _rawRunner('[]'));

      assertEquals(cache.read('/tmp/input/a.md').action, CLASSIFY_ACTIONS.ERROR);
      assertEquals(cache.read('/tmp/input/b.md').action, CLASSIFY_ACTIONS.ERROR);
      assertEquals(
        cache.read('/tmp/input/a.md').project,
        undefined,
        'a.md に project が書かれている（misc へ移動する）',
      );
      assertEquals(
        cache.read('/tmp/input/b.md').project,
        undefined,
        'b.md に project が書かれている（misc へ移動する）',
      );
    });

    it('[Error] T-CL-PC-10-02: 空配列応答 → warn に「AI 応答が空配列」と生出力が出て「JSON パース失敗」は出ない', async () => {
      const metas = [_makeClassifyChatlogEntry('a.md')];
      const projects: ProjectDicEntry = { app1: {}, misc: {} };

      await processChunk(metas, projects, model, cache, new AbortController(), _rawRunner('[]'));

      assertEquals(
        loggerStub.warnLogs.some((l) => l.includes('AI 応答が空配列')),
        true,
        '空配列専用の警告が warnLogs に記録されていない',
      );
      assertEquals(
        loggerStub.warnLogs.some((l) => l.includes('[]')),
        true,
        '生出力が warnLogs に記録されていない',
      );
      assertEquals(
        loggerStub.warnLogs.some((l) => l.includes('JSON パース失敗')),
        false,
        '空配列応答が JSON パース失敗として報告されている',
      );
    });

    it('[Error] T-CL-PC-10-03: 空配列応答 → 処理した filePath 一覧（2件）が返される', async () => {
      const metas = [_makeClassifyChatlogEntry('a.md'), _makeClassifyChatlogEntry('b.md')];
      const projects: ProjectDicEntry = { app1: {}, misc: {} };

      const result = await processChunk(metas, projects, model, cache, new AbortController(), _rawRunner('[]'));

      assertEquals(result, ['/tmp/input/a.md', '/tmp/input/b.md']);
    });
  });

  /**
   * エッジケース: ファイル名が一致しない場合の FALLBACK_PROJECT 使用。
   */
  describe('When: エッジケース', () => {
    let mockHandle: CommandMockHandle;
    let loggerStub: LoggerStub;
    let model: string;
    let cache: ChatlogCache<ClassifyCache>;

    beforeEach(async () => {
      model = DEFAULT_AI_MODEL;
      loggerStub = makeLoggerStub();
      cache = await _makeEmptyClassifyCache();
      // "b.md" の結果を返すが、対象ファイルは "a.md"
      const response = JSON.stringify([
        { file: 'b.md', project: 'app1', confidence: 0.9, reason: 'matched' },
      ]);
      mockHandle = installCommandMock(
        makeClaudeJsonMock(response),
      );
    });

    afterEach(() => {
      mockHandle.restore();
      loggerStub.restore();
    });

    it('[Edge] T-CL-PC-04-01: ファイル名不一致 → cache に FALLBACK_PROJECT が設定される', async () => {
      const metas = [_makeClassifyChatlogEntry('a.md')];
      const projects: ProjectDicEntry = { app1: {}, misc: {} };

      await processChunk(metas, projects, model, cache, new AbortController());

      assertEquals(cache.read('/tmp/input/a.md').project, FALLBACK_PROJECT);
    });

    it('[Edge] T-CL-PC-05-01: 空チャンク → 空配列を返す', async () => {
      const metas: ChatlogEntry[] = [];
      const projects: ProjectDicEntry = { app1: {}, misc: {} };

      const result = await processChunk(metas, projects, model, cache, new AbortController());

      assertEquals(result, []);
    });

    it('[Edge] T-CL-PC-06-01: AI応答に同じfile名が2件含まれる → 先頭要素のprojectが採用される', async () => {
      mockHandle.restore();
      loggerStub.restore();
      loggerStub = makeLoggerStub();
      const response = JSON.stringify([
        { file: 'a.md', project: 'app1', confidence: 0.9, reason: 'matched first' },
        { file: 'a.md', project: 'app2', confidence: 0.8, reason: 'matched second' },
      ]);
      mockHandle = installCommandMock(
        makeClaudeJsonMock(response),
      );

      const metas = [_makeClassifyChatlogEntry('a.md')];
      const projects: ProjectDicEntry = { app1: {}, app2: {}, misc: {} };

      await processChunk(metas, projects, model, cache, new AbortController());

      assertEquals(cache.read('/tmp/input/a.md').project, 'app1');
    });

    it('[Edge] T-CL-PC-10-04: コードフェンス付き空配列応答 → action: ERROR かつ warn に「AI 応答が空配列」が出る', async () => {
      const metas = [_makeClassifyChatlogEntry('a.md')];
      const projects: ProjectDicEntry = { app1: {}, misc: {} };

      await processChunk(
        metas,
        projects,
        model,
        cache,
        new AbortController(),
        _rawRunner(_FENCED_EMPTY_ARRAY),
      );

      assertEquals(cache.read('/tmp/input/a.md').action, CLASSIFY_ACTIONS.ERROR);
      assertEquals(
        loggerStub.warnLogs.some((l) => l.includes('AI 応答が空配列')),
        true,
        '空配列専用の警告が warnLogs に記録されていない',
      );
    });
  });
});

/**
 * `processChunk` の catch 判定を `isAbortingAiError` へ差し替えたことを検証するスイート。
 *
 * `aiRunnerProvider` 引数へ「指定の例外を投げるスタブ」を注入し、中断すべき `ChatlogError` のみが
 * re-throw され、それ以外は従来どおり握りつぶされてチャンク全件 `action: ERROR` になることを確認する。
 *
 * テスト ID 範囲: T-CL-LAB-01 〜 T-CL-LAB-03
 *
 * @see processChunk
 * @see isAbortingAiError
 */
describe('processChunk — llama 中断側判定（isAbortingAiError）', () => {
  describe('When: aiRunnerProvider が例外を投げる', () => {
    let loggerStub: LoggerStub;
    let model: string;
    let cache: ChatlogCache<ClassifyCache>;
    let projects: ProjectDicEntry;

    beforeEach(async () => {
      model = DEFAULT_AI_MODEL;
      loggerStub = makeLoggerStub();
      cache = await _makeEmptyClassifyCache();
      projects = { app1: {}, misc: {} };
    });

    afterEach(() => {
      loggerStub.restore();
    });

    it('[Normal] T-CL-LAB-01-01: AiError/ExitFailure → throw せずチャンク全件が action: ERROR として cache に書かれる', async () => {
      const metas = [_makeClassifyChatlogEntry('a.md'), _makeClassifyChatlogEntry('b.md')];
      const runner = _throwingRunner(new ChatlogError('AiError', 'ExitFailure'));

      const result = await processChunk(metas, projects, model, cache, new AbortController(), runner);

      assertEquals(result, ['/tmp/input/a.md', '/tmp/input/b.md']);
      assertEquals(cache.read('/tmp/input/a.md').action, CLASSIFY_ACTIONS.ERROR);
      assertEquals(cache.read('/tmp/input/b.md').action, CLASSIFY_ACTIONS.ERROR);
    });

    it('[Error] T-CL-LAB-02-01: AiError/BackendUnavailable → 同じ ChatlogError が再 throw され cache には書き込まれない', async () => {
      const metas = [_makeClassifyChatlogEntry('a.md')];
      const thrown = new ChatlogError('AiError', 'BackendUnavailable');

      const error = await assertRejects(
        () => processChunk(metas, projects, model, cache, new AbortController(), _throwingRunner(thrown)),
        ChatlogError,
      );

      assertStrictEquals(error, thrown);
      assertEquals(cache.read('/tmp/input/a.md'), {});
    });

    it('[Edge] T-CL-LAB-03-01: 非 AiError（素の Error）→ 従来どおり throw せず全件 action: ERROR が書き込まれる', async () => {
      const metas = [_makeClassifyChatlogEntry('a.md'), _makeClassifyChatlogEntry('b.md')];
      const runner = _throwingRunner(new Error('boom'));

      const result = await processChunk(metas, projects, model, cache, new AbortController(), runner);

      assertEquals(result, ['/tmp/input/a.md', '/tmp/input/b.md']);
      assertEquals(cache.read('/tmp/input/a.md').action, CLASSIFY_ACTIONS.ERROR);
      assertEquals(cache.read('/tmp/input/b.md').action, CLASSIFY_ACTIONS.ERROR);
    });
  });
});

/**
 * `processChunk` が `aiRunnerProvider` へ出力契約（structured-output §4.3.1 #1）を渡すことを検証するスイート。
 *
 * `options` を捕捉するスタブを注入し、`options.outputContract` を契約定義と丸ごと比較する。
 *
 * 出力契約違反（`ResponseSchemaViolation`）が続行側として扱われることも検証する。
 *
 * テスト ID 範囲: T-CL-OCT-01 〜 T-CL-OCT-03
 *
 * @see processChunk
 */
describe('processChunk — 出力契約（outputContract）', () => {
  describe('When: aiRunnerProvider を呼び出す', () => {
    let loggerStub: LoggerStub;
    let cache: ChatlogCache<ClassifyCache>;

    beforeEach(async () => {
      loggerStub = makeLoggerStub();
      cache = await _makeEmptyClassifyCache();
    });

    afterEach(() => {
      loggerStub.restore();
    });

    it('[Normal] T-CL-OCT-01-01: options に #1 json-array 契約 (maxTokens 256) が渡り、model / signal も従来どおり渡る', async () => {
      const metas = [_makeClassifyChatlogEntry('a.md')];
      const projects: ProjectDicEntry = { app1: {}, app2: {}, misc: {} };
      const ctl = new AbortController();
      let captured: RunAIOptions | undefined;
      const runner: AiRunnerProvider = (_system, _user, options) => {
        captured = options;
        return Promise.resolve('[]');
      };

      await processChunk(metas, projects, 'sonnet', cache, ctl, runner);

      assertEquals(captured?.outputContract, {
        contract: 'json-array',
        properties: {
          file: { type: 'string' },
          project: { type: 'string', values: ['app1', 'app2', 'misc'], fallback: 'misc' },
          confidence: { type: 'number' },
          reason: { type: 'string' },
        },
        maxTokens: 256,
      });
      assertEquals(captured?.model, 'sonnet');
      assertStrictEquals(captured?.signal, ctl.signal);
    });
  });

  /** 出力契約違反（`ResponseSchemaViolation`）を続行側として扱うケース（DR-18 / R-008）。 */
  describe('When: aiRunnerProvider が ResponseSchemaViolation を投げる', () => {
    let loggerStub: LoggerStub;
    let cache: ChatlogCache<ClassifyCache>;

    beforeEach(async () => {
      loggerStub = makeLoggerStub();
      cache = await _makeEmptyClassifyCache();
    });

    afterEach(() => {
      loggerStub.restore();
    });

    it('[Error] T-CL-OCT-02-01: throw せずチャンク全件が action: ERROR として cache に書かれ、signal は abort されない', async () => {
      const metas = [_makeClassifyChatlogEntry('a.md'), _makeClassifyChatlogEntry('b.md')];
      const projects: ProjectDicEntry = { app1: {}, app2: {}, misc: {} };
      const ctl = new AbortController();
      const runner = _throwingRunner(new ChatlogError('AiError', 'ResponseSchemaViolation', 'schema violation'));

      const result = await processChunk(metas, projects, 'sonnet', cache, ctl, runner);

      assertEquals(result, ['/tmp/input/a.md', '/tmp/input/b.md']);
      assertEquals(cache.read('/tmp/input/a.md').action, CLASSIFY_ACTIONS.ERROR);
      assertEquals(cache.read('/tmp/input/b.md').action, CLASSIFY_ACTIONS.ERROR);
      assertEquals(ctl.signal.aborted, false);
    });
  });

  /**
   * `outputContract.maxTokens` がチャンクに載せたファイル数に比例することを検証する（ai-backend DR-37）。
   * 期待値は定数を参照せず数値リテラルで書く（定数値の変更を検出するため）。
   */
  describe('When: チャンクのファイル数に応じた maxTokens で aiRunnerProvider を呼び出す', () => {
    const _projects: ProjectDicEntry = { app1: {}, app2: {}, misc: {} };
    let loggerStub: LoggerStub;
    let cache: ChatlogCache<ClassifyCache>;

    beforeEach(async () => {
      loggerStub = makeLoggerStub();
      cache = await _makeEmptyClassifyCache();
    });

    afterEach(() => {
      loggerStub.restore();
    });

    it('[Normal] T-CL-OCT-03-01: 2 ファイル → maxTokens 512', async () => {
      const metas = [_makeClassifyChatlogEntry('a.md'), _makeClassifyChatlogEntry('b.md')];
      const captured: (RunAIOptions | undefined)[] = [];

      await processChunk(metas, _projects, 'sonnet', cache, new AbortController(), _makeCapturingRunner(captured));

      assertEquals(captured.map((o) => o?.outputContract?.maxTokens), [512]);
    });

    it('[Error] T-CL-OCT-03-02: 3 ファイル・runner が Error(boom) → maxTokens 768 で呼ばれ、3 件とも action: ERROR', async () => {
      const metas = ['a.md', 'b.md', 'c.md'].map((name) => _makeClassifyChatlogEntry(name));
      const captured: (RunAIOptions | undefined)[] = [];
      const runner = _makeCapturingRunner(captured, () => Promise.reject(new Error('boom')));

      await processChunk(metas, _projects, 'sonnet', cache, new AbortController(), runner);

      assertEquals(captured.map((o) => o?.outputContract?.maxTokens), [768]);
      assertEquals(
        metas.map((m) => cache.read(m.filePath!).action),
        [CLASSIFY_ACTIONS.ERROR, CLASSIFY_ACTIONS.ERROR, CLASSIFY_ACTIONS.ERROR],
      );
    });

    it('[Edge] T-CL-OCT-03-03: chunkSize 上限の 10 ファイル → maxTokens 2560', async () => {
      const metas = Array.from(
        { length: 10 },
        (_, i) => _makeClassifyChatlogEntry(`f${String(i + 1).padStart(2, '0')}.md`),
      );
      const captured: (RunAIOptions | undefined)[] = [];

      await processChunk(metas, _projects, 'sonnet', cache, new AbortController(), _makeCapturingRunner(captured));

      assertEquals(captured.map((o) => o?.outputContract?.maxTokens), [2560]);
    });

    it('[Edge] T-CL-OCT-03-04: 0 ファイル → runner は呼ばれず（maxTokens 0 の要求を出さない）戻り値は []', async () => {
      const captured: (RunAIOptions | undefined)[] = [];

      const result = await processChunk(
        [],
        _projects,
        'sonnet',
        cache,
        new AbortController(),
        _makeCapturingRunner(captured),
      );

      assertEquals(result, []);
      assertEquals(captured.length, 0);
    });
  });
});
