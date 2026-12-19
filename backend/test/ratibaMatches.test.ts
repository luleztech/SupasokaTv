import test from 'node:test';
import assert from 'node:assert/strict';
import {
  classifyMatchStatus,
  computeLeaguePriority,
  matchGoalTopic,
  normalizeDateKey,
  parseIncidentsPayload,
  parseLiveScoreTimestampEat,
} from '../dist/services/ratibaMatches.js';

test('parseLiveScoreTimestampEat parses YYYYMMDDHHmmss in EAT (+3)', () => {
  const parsed = parseLiveScoreTimestampEat(20261219160000);
  assert.equal(parsed.dateKey, '2026-12-19');
  assert.equal(parsed.kickoffTime, '16:00');
  assert.equal(parsed.startEpochMs, Date.UTC(2026, 11, 19, 13, 0, 0));
});

test('computeLeaguePriority always pins Tanzania Premier League at priority 1', () => {
  const tz = computeLeaguePriority({
    countryCode: 'tanzania',
    countryName: 'Tanzania',
    leagueName: 'Premier League',
    stageCode: 'premier-league',
  });
  assert.equal(tz.isTanzania, true);
  assert.equal(tz.priority, 1);

  const epl = computeLeaguePriority({
    countryCode: 'england',
    countryName: 'England',
    leagueName: 'Premier League',
    stageCode: 'premier-league',
  });
  assert.equal(epl.isTanzania, false);
  assert.equal(epl.priority, 3);
  assert.ok(tz.priority < epl.priority);
});

test('classifyMatchStatus distinguishes live, finished, upcoming, and postponed', () => {
  assert.equal(classifyMatchStatus(3, "67'").status, 'live');
  assert.equal(classifyMatchStatus(2, 'HT').status, 'live');
  assert.equal(classifyMatchStatus(6, 'FT').status, 'finished');
  assert.equal(classifyMatchStatus(1, 'NS').status, 'upcoming');
  assert.equal(classifyMatchStatus(9, 'PST').status, 'postponed');
});

test('parseIncidentsPayload extracts nested goal scorer, assist, and cards', () => {
  const list = parseIncidentsPayload({
    Incs: {
      '1': [
        { Min: 12, Nm: 1, Pn: 'K. Denis', IT: 43 },
        {
          Min: 34,
          Nm: 2,
          Sc: [0, 1],
          Incs: [
            { Min: 34, Nm: 2, Pn: 'C. Chama', IT: 36 },
            { Min: 34, Nm: 2, Pn: 'P. Mzize', IT: 63 },
          ],
        },
      ],
    },
  });
  assert.equal(list.length, 2);
  assert.equal(list[0]?.type, 'yellow');
  assert.equal(list[0]?.playerName, 'K. Denis');
  assert.equal(list[1]?.type, 'goal');
  assert.equal(list[1]?.teamSide, 'away');
  assert.equal(list[1]?.playerName, 'C. Chama');
  assert.equal(list[1]?.assistName, 'P. Mzize');
  assert.equal(list[1]?.scoreAfter, '0 - 1');
});

test('normalizeDateKey and matchGoalTopic sanitize inputs safely', () => {
  assert.equal(normalizeDateKey('20261219'), '2026-12-19');
  assert.equal(normalizeDateKey('2026-12-19'), '2026-12-19');
  assert.equal(matchGoalTopic('1843513'), 'match_goal_1843513');
});
