// src: scripts/types/filter-decision.const.types.ts
// @(#): Claude CLI 判定結果の識別子定数と派生型定義
//
// Copyright (c) 2026- atsushifx <https://github.com/atsushifx>
//
// This software is released under the MIT License.
// https://opensource.org/licenses/MIT

/** Claude CLI が返す判定識別子。`FilterDecision` のリテラル直書きを置き換える。 */
export const FILTER_DECISIONS = {
  KEEP: 'KEEP',
  DISCARD: 'DISCARD',
  ERROR: 'ERROR',
  EMPTY: '',
} as const;

/** `FILTER_DECISIONS` の値から派生したユニオン型。`'KEEP' | 'DISCARD' | 'ERROR' | ''` と等価。 */
export type FilterDecision = typeof FILTER_DECISIONS[keyof typeof FILTER_DECISIONS];

/**
 * AI が判定表に当てはめて返すランク。A が最も価値が高く、E が最も低い。
 * 値は判定（`FILTER_DECISIONS`）と対応づけられている（`GRADE_DECISIONS`）。
 */
export const FILTER_GRADES = {
  A: 'A',
  B: 'B',
  C: 'C',
  D: 'D',
  E: 'E',
} as const;

/** `FILTER_GRADES` の値から派生したユニオン型。`'A' | 'B' | 'C' | 'D' | 'E'` と等価。 */
export type FilterGrade = typeof FILTER_GRADES[keyof typeof FILTER_GRADES];

/** ランクが示す判定。A〜C は KEEP、D〜E は DISCARD。システムプロンプトの判定表と一致させる。 */
export const GRADE_DECISIONS: Readonly<
  Record<FilterGrade, typeof FILTER_DECISIONS.KEEP | typeof FILTER_DECISIONS.DISCARD>
> = {
  A: FILTER_DECISIONS.KEEP,
  B: FILTER_DECISIONS.KEEP,
  C: FILTER_DECISIONS.KEEP,
  D: FILTER_DECISIONS.DISCARD,
  E: FILTER_DECISIONS.DISCARD,
};
