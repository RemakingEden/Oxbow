// Match the mobile map's marker hit area so nearby spots become one choice.
export const markerWidthPixels = 80;
export const markerHeightPixels = 72;

export function groupSpotsByMarkerOverlap(spots, positionOf) {
  const positions = spots.map(positionOf);
  const parents = spots.map((_, index) => index);
  const cells = new Map();

  function rootOf(index) {
    while (parents[index] !== index) {
      parents[index] = parents[parents[index]];
      index = parents[index];
    }
    return index;
  }

  function join(first, second) {
    const firstRoot = rootOf(first);
    const secondRoot = rootOf(second);
    parents[Math.max(firstRoot, secondRoot)] = Math.min(firstRoot, secondRoot);
  }

  for (let index = 0; index < positions.length; index++) {
    const position = positions[index];
    const cellX = Math.floor(position.x / markerWidthPixels);
    const cellY = Math.floor(position.y / markerHeightPixels);
    for (let nearbyX = cellX - 1; nearbyX <= cellX + 1; nearbyX++) {
      for (let nearbyY = cellY - 1; nearbyY <= cellY + 1; nearbyY++) {
        const candidates = cells.get(`${nearbyX},${nearbyY}`) || [];
        if (nearbyX === cellX && nearbyY === cellY && candidates.length) {
          join(index, candidates[0]);
          continue;
        }
        for (const candidate of candidates) {
          const differenceX = position.x - positions[candidate].x;
          const differenceY = position.y - positions[candidate].y;
          if (Math.abs(differenceX) < markerWidthPixels && Math.abs(differenceY) < markerHeightPixels) {
            join(index, candidate);
            break;
          }
        }
      }
    }
    const key = `${cellX},${cellY}`;
    if (!cells.has(key)) cells.set(key, []);
    cells.get(key).push(index);
  }

  const groups = new Map();
  for (let index = 0; index < spots.length; index++) {
    const root = rootOf(index);
    if (!groups.has(root)) groups.set(root, []);
    groups.get(root).push(spots[index]);
  }
  return [...groups.values()];
}

export function centerOfSpotGroup(group, positionOf) {
  const sum = group.reduce((center, spot) => {
    const position = positionOf(spot);
    return { x: center.x + position.x, y: center.y + position.y };
  }, { x: 0, y: 0 });
  return { x: sum.x / group.length, y: sum.y / group.length };
}
