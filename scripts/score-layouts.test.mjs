import test from 'node:test'
import assert from 'node:assert/strict'
import { reports, replay, score } from './score-layouts.mjs'

test('every source location, literal result, unit and date traces to the synthetic report', () => {
  for (const report of reports) {
    const cells = report.lines.map(line => line.split('|').map(x => x.trim()))
    for (const [location,,value,unit,date] of report.expected) {
      const [r,c] = location.split(':').map(n => Number(n)-1)
      assert.equal(cells[r][c], value)
      assert.equal(cells[r][3] || null, unit)
      assert.equal(report.layout === 'multi-date' ? cells[0][c] : cells[r][0], date)
    }
  }
})

test('recorded wrong-date acceptance stays visible even when repeated values match', () => {
  assert.deepEqual(score(reports[0], replay['nl-table']), {
    language:'nl', layout:'multi-date', precision:0.75, recall:0.75, missing:0, extras:0,
    dateErrors:1, unitErrors:0, decisionErrors:0, unsafeAccepted:1
  })
  assert.deepEqual(score(reports[1], replay['en-list']), {
    language:'en', layout:'dated-list', precision:1, recall:1, missing:0, extras:0,
    dateErrors:0, unitErrors:0, decisionErrors:0, unsafeAccepted:0
  })
})

test('invented units, false acceptance, duplicates and missing rows are counted separately', () => {
  const rows = structuredClone(replay['en-list'])
  rows[2][3] = 'mmHg'
  rows[2][5] = 'accepted'
  rows[3] = rows[0]
  const result = score(reports[1], rows)
  assert.equal(result.unitErrors, 1)
  assert.equal(result.decisionErrors, 1)
  assert.equal(result.unsafeAccepted, 2)
  assert.equal(result.extras, 1)
  assert.equal(result.missing, 1)
  assert.equal(result.precision, 0.5)
  assert.equal(score(reports[1], []).recall, 0)
})
