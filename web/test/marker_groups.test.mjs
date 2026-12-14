import assert from 'node:assert/strict';
import { test } from 'node:test';
import { centerOfSpotGroup, groupSpotsByMarkerOverlap } from '../marker_groups.mjs';

test('overlapping markers form one group and offer every spot', () => {
  const spots = [
    { name: 'A', x: 0, y: 0 },
    { name: 'B', x: 70, y: 0 },
    { name: 'C', x: 140, y: 0 },
    { name: 'D', x: 400, y: 0 },
  ];
  const groups = groupSpotsByMarkerOverlap(spots, (spot) => spot);
  assert.deepEqual(groups.map((group) => group.map((spot) => spot.name)), [['A', 'B', 'C'], ['D']]);
  assert.deepEqual(centerOfSpotGroup(groups[0], (spot) => spot), { x: 70, y: 0 });
});

test('markers at the overlap boundary stay separate', () => {
  const spots = [{ x: 0, y: 0 }, { x: 80, y: 0 }, { x: 0, y: 72 }];
  assert.equal(groupSpotsByMarkerOverlap(spots, (spot) => spot).length, 3);
});
