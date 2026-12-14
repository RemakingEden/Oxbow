const uuid = /^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$/;
const supportedMethods = ['sift_similarity', 'ecc_rigid', 'sift_perspective'];

export function validId(value) {
  return typeof value === 'string' && uuid.test(value);
}

export function parseViewerUrl(input) {
  const page = new URL(input);
  const projectValues = page.searchParams.getAll('projectUrl');
  const spotValues = page.searchParams.getAll('spotId');
  if (projectValues.length > 1 || spotValues.length > 1) {
    throw new Error('Use one project URL and one spot ID.');
  }
  const projectInput = projectValues[0];
  if (!projectInput && spotValues.length) {
    throw new Error('A spot link also needs a project URL.');
  }
  if (!projectInput) return { projectUrl: null, spotId: null };
  let project;
  try {
    project = new URL(projectInput);
  } catch {
    throw new Error('Enter a full HTTPS project URL.');
  }
  if (
    project.protocol !== 'https:' ||
    !project.hostname ||
    project.username ||
    project.password ||
    project.search ||
    project.hash
  ) {
    throw new Error('Enter a full HTTPS project URL without a query or password.');
  }
  const spotId = spotValues[0] || null;
  if (spotId !== null && !validId(spotId)) {
    throw new Error('The spot ID is not valid.');
  }
  return {
    projectUrl: project.href.replace(/\/+$/, ''),
    spotId,
  };
}

export function viewerUrl(pageUrl, projectUrl, spotId = null) {
  const target = new URL(pageUrl);
  target.search = '';
  target.hash = '';
  target.searchParams.set('projectUrl', projectUrl);
  if (spotId) target.searchParams.set('spotId', spotId);
  return target.href;
}

export function appLink(projectUrl, spotId = null) {
  const target = new URL('oxbow://open');
  target.searchParams.set('projectUrl', projectUrl);
  if (spotId) target.searchParams.set('spotId', spotId);
  return target.href;
}

function isRecord(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
}

export function parseProject(value) {
  if (
    !isRecord(value) ||
    value.apiVersion !== 1 ||
    !validId(value.installationId) ||
    typeof value.name !== 'string' ||
    !value.name.trim() ||
    value.name.length > 200 ||
    !isRecord(value.map) ||
    typeof value.map.tileUrl !== 'string' ||
    typeof value.map.attribution !== 'string'
  ) {
    throw new Error('This address did not return a compatible project.');
  }
  const tileUrl = value.map.tileUrl;
  let tile;
  try {
    tile = new URL(tileUrl);
  } catch {
    throw new Error('This project has an invalid map provider.');
  }
  if (
    tile.protocol !== 'https:' ||
    tile.username ||
    tile.password ||
    !['{z}', '{x}', '{y}'].every((part) => tileUrl.includes(part))
  ) {
    throw new Error('This project has an invalid map provider.');
  }
  const stabilisation = value.stabilisation ?? { enabled: false, methods: [], defaultMethod: 'original' };
  if (
    !isRecord(stabilisation) ||
    typeof stabilisation.enabled !== 'boolean' ||
    !Array.isArray(stabilisation.methods) ||
    stabilisation.methods.some((method) => !supportedMethods.includes(method)) ||
    new Set(stabilisation.methods).size !== stabilisation.methods.length ||
    (stabilisation.defaultMethod !== 'original' && !stabilisation.methods.includes(stabilisation.defaultMethod)) ||
    (!stabilisation.enabled && (stabilisation.methods.length || stabilisation.defaultMethod !== 'original'))
  ) {
    throw new Error('This project has an invalid alignment setting.');
  }
  return {
    name: value.name.trim(),
    installationId: value.installationId,
    tileUrl,
    attribution: value.map.attribution,
    stabilisation,
  };
}

export function parseStabilisationPage(value, projectId, spotId) {
  if (
    !isRecord(value) ||
    value.installationId !== projectId ||
    value.spotId !== spotId ||
    !Array.isArray(value.methods) ||
    value.methods.some((method) => !supportedMethods.includes(method)) ||
    new Set(value.methods).size !== value.methods.length ||
    (value.defaultMethod !== 'original' && !value.methods.includes(value.defaultMethod)) ||
    !Array.isArray(value.observations) ||
    value.observations.length > 200 ||
    (value.nextCursor !== null && !validId(value.nextCursor))
  ) {
    throw new Error('This project returned invalid alignment status.');
  }
  const ready = new Set();
  for (const row of value.observations) {
    if (!isRecord(row) || !validId(row.observationId) || !isRecord(row.methods)) {
      throw new Error('This project returned invalid alignment status.');
    }
    const result = row.methods[value.defaultMethod];
    if (result?.state === 'ready' && /^[a-f0-9]{64}$/.test(result.checksum)) {
      ready.add(row.observationId);
    }
  }
  return { methods: value.methods, defaultMethod: value.defaultMethod, ready, nextCursor: value.nextCursor };
}

export function parseSpot(value, expectedId) {
  if (
    !isRecord(value) ||
    !validId(value.spotId) ||
    value.spotId !== expectedId ||
    !validId(value.observationId) ||
    typeof value.name !== 'string' ||
    !value.name.trim() ||
    !isRecord(value.position) ||
    !Number.isFinite(value.position.latitude) ||
    !Number.isFinite(value.position.longitude) ||
    Math.abs(value.position.latitude) > 90 ||
    Math.abs(value.position.longitude) > 180 ||
    typeof value.capturedAt !== 'string' ||
    Number.isNaN(Date.parse(value.capturedAt))
  ) {
    throw new Error('This project returned an invalid spot.');
  }
  return {
    spotId: value.spotId,
    observationId: value.observationId,
    name: value.name.trim(),
    latitude: value.position.latitude,
    longitude: value.position.longitude,
    capturedAt: value.capturedAt,
  };
}

export function parseHistoryPage(value, projectId, spotId) {
  if (
    !isRecord(value) ||
    value.installationId !== projectId ||
    value.spotId !== spotId ||
    !Array.isArray(value.observations) ||
    value.observations.length > 200 ||
    (value.nextCursor !== null && !validId(value.nextCursor))
  ) {
    throw new Error('This project returned invalid photo history.');
  }
  const observations = value.observations.map((row) => {
    if (
      !isRecord(row) ||
      !validId(row.observationId) ||
      typeof row.capturedAt !== 'string' ||
      Number.isNaN(Date.parse(row.capturedAt)) ||
      !isRecord(row.image) ||
      !/^[a-f0-9]{64}$/.test(row.image.checksum) ||
      !Number.isInteger(row.image.length) ||
      row.image.length < 1 ||
      row.image.length > 26214400
    ) {
      throw new Error('This project returned invalid photo history.');
    }
    return {
      observationId: row.observationId,
      capturedAt: row.capturedAt,
      checksum: row.image.checksum,
    };
  });
  return { observations, nextCursor: value.nextCursor };
}
