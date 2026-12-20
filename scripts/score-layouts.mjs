import { readFileSync } from 'node:fs'
import { pathToFileURL } from 'node:url'

const read = name => JSON.parse(readFileSync(new URL('../TestCorpus/layouts/' + name + '.json', import.meta.url)))
export const reports = read('reports')
export const replay = read('replay')

export function score({language, layout, expected}, rows) {
  const pending = new Map(expected.map(row => [row[0], row]))
  if (pending.size !== expected.length) throw Error('Duplicate truth location')
  let exact = 0, dateErrors = 0, unitErrors = 0, extras = 0, decisionErrors = 0, unsafeAccepted = 0
  for (const row of rows) {
    const truth = pending.get(row[0])
    pending.delete(row[0])
    const correct = truth && truth.slice(1,5).every((v,i) => v === row[i+1])
    if (!truth) extras++
    else {
      if (correct) exact++
      if (row[3] !== truth[3]) unitErrors++
      if (row[4] !== truth[4]) dateErrors++
      if (row[5] !== truth[5]) decisionErrors++
    }
    if (row[5] === 'accepted' && (!correct || truth[5] !== 'accepted')) unsafeAccepted++
  }
  return {language, layout, precision: rows.length ? exact / rows.length : 0,
    recall: exact / expected.length, missing: pending.size, extras,
    dateErrors, unitErrors, decisionErrors, unsafeAccepted}
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href)
  console.table(reports.map(report => score(report, replay[report.id])))
