import { appInfoUrl } from './config.mjs';
import { centerOfSpotGroup, groupSpotsByMarkerOverlap } from './marker_groups.mjs';
import {
  appLink,
  parseHistoryPage,
  parseProject,
  parseSpot,
  parseStabilisationPage,
  parseViewerUrl,
  viewerUrl,
} from './model.mjs';

const $ = (id) => document.getElementById(id);
const views = ['intro', 'status-panel', 'map-view', 'spot-view'];
const imageUrls = new Set();
const maxJsonBytes = 1024 * 1024;
const maxImageBytes = 26 * 1024 * 1024;
const maxAlignedImageBytes = 96 * 1024 * 1024;

function showView(id) {
  for (const view of views) $(view).hidden = view !== id;
}

function showStatus(title, message, isError = false, mapUrl = null) {
  $('status-icon').textContent = isError ? '!' : '◌';
  $('status-title').textContent = title;
  $('status-message').textContent = message;
  $('status-map-link').hidden = !mapUrl;
  if (mapUrl) $('status-map-link').href = mapUrl;
  showView('status-panel');
}

function endpoint(baseUrl, path) {
  return `${baseUrl}${path}`;
}

async function readLimited(response, maximum) {
  const length = Number(response.headers.get('content-length'));
  if (Number.isFinite(length) && length > maximum) {
    throw new Error('This project returned more data than the viewer can display.');
  }
  if (!response.body) throw new Error('The project returned an empty response.');
  const reader = response.body.getReader();
  const chunks = [];
  let size = 0;
  let finished = false;
  try {
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      size += value.byteLength;
      if (size > maximum) throw new Error('This project returned more data than the viewer can display.');
      chunks.push(value);
    }
    finished = true;
  } finally {
    if (!finished) await reader.cancel().catch(() => {});
    reader.releaseLock();
  }
  return new Blob(chunks);
}

async function request(url, installationId = null, timeout = 45000) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeout);
  try {
    const headers = { Accept: 'application/json' };
    if (installationId) headers['X-Rewilding-Installation'] = installationId;
    const response = await fetch(url, {
      method: 'GET',
      headers,
      redirect: 'error',
      credentials: 'omit',
      signal: controller.signal,
    });
    if (response.status === 404) throw new Error('This spot is unavailable or has been removed.');
    if (!response.ok) throw new Error(`The project returned HTTP ${response.status}.`);
    return { response, finish: () => clearTimeout(timer) };
  } catch (error) {
    clearTimeout(timer);
    if (error?.name === 'AbortError') throw new Error('The project took too long to respond. Try again.');
    throw error;
  }
}

async function getJson(url, installationId = null) {
  const { response, finish } = await request(url, installationId);
  try {
    const bytes = await readLimited(response, maxJsonBytes);
    try {
      return JSON.parse(await bytes.text());
    } catch {
      throw new Error('This project returned invalid data.');
    }
  } finally {
    finish();
  }
}

function assertIdentity(value, project) {
  if (value?.installationId !== project.installationId) {
    throw new Error('The project identity changed. Check the link before continuing.');
  }
}

async function getSpots(baseUrl, project) {
  const spots = [];
  let cursor = null;
  const seen = new Set();
  for (let page = 0; page < 50; page++) {
    const suffix = cursor ? `&after=${encodeURIComponent(cursor)}` : '';
    const body = await getJson(endpoint(baseUrl, `/api/v1/spots?limit=200${suffix}`), project.installationId);
    assertIdentity(body, project);
    if (!Array.isArray(body.spots) || body.spots.length > 200) throw new Error('This project returned an invalid spot list.');
    for (const row of body.spots) {
      const spot = parseSpot(row, row?.spotId);
      if (seen.has(spot.spotId)) throw new Error('This project returned a duplicate spot.');
      seen.add(spot.spotId);
      spots.push(spot);
    }
    if (body.nextCursor === null) return spots;
    if (typeof body.nextCursor !== 'string' || body.nextCursor === cursor) throw new Error('This project returned an invalid spot list.');
    cursor = body.nextCursor;
  }
  throw new Error('This project has too many spots for this viewer.');
}

async function getHistory(baseUrl, project, spot) {
  const rows = [];
  let cursor = null;
  const seen = new Set();
  for (let page = 0; page < 50; page++) {
    const suffix = cursor ? `&after=${encodeURIComponent(cursor)}` : '';
    const body = await getJson(endpoint(baseUrl, `/api/v1/spots/${spot.spotId}/observations?limit=200${suffix}`), project.installationId);
    const parsed = parseHistoryPage(body, project.installationId, spot.spotId);
    for (const row of parsed.observations) {
      if (seen.has(row.observationId)) throw new Error('This project returned duplicate photos.');
      seen.add(row.observationId);
      rows.push(row);
    }
    if (parsed.nextCursor === null) return rows;
    if (parsed.nextCursor === cursor) throw new Error('This project returned invalid photo history.');
    cursor = parsed.nextCursor;
  }
  throw new Error('This spot has too many photos for this viewer.');
}

async function getStabilisation(baseUrl, project, spot) {
  if (project.stabilisation.defaultMethod === 'original') {
    return { defaultMethod: 'original', ready: new Set() };
  }
  const ready = new Set();
  let cursor = null;
  let defaultMethod = null;
  let methods = null;
  for (let page = 0; page < 50; page++) {
    const suffix = cursor ? `&after=${encodeURIComponent(cursor)}` : '';
    const body = await getJson(endpoint(baseUrl, `/api/v1/spots/${spot.spotId}/stabilisation?limit=200${suffix}`), project.installationId);
    const parsed = parseStabilisationPage(body, project.installationId, spot.spotId);
    if (defaultMethod !== null && (defaultMethod !== parsed.defaultMethod || methods !== parsed.methods.join(','))) {
      throw new Error('This project changed its alignment status during loading.');
    }
    defaultMethod = parsed.defaultMethod;
    methods = parsed.methods.join(',');
    for (const id of parsed.ready) ready.add(id);
    if (parsed.nextCursor === null) return { defaultMethod, ready };
    if (parsed.nextCursor === cursor) throw new Error('This project returned invalid alignment status.');
    cursor = parsed.nextCursor;
  }
  throw new Error('This spot has too many photos for this viewer.');
}

function mapLink(baseUrl) {
  return viewerUrl(location.href, baseUrl);
}

function spotLink(baseUrl, spotId) {
  return viewerUrl(location.href, baseUrl, spotId);
}

function addMapMarkerGroup(layer, map, leaflet, group, baseUrl) {
  const positionOf = (spot) => map.latLngToLayerPoint([spot.latitude, spot.longitude]);
  const center = centerOfSpotGroup(group, positionOf);
  const isGroup = group.length > 1;
  const marker = leaflet.marker(map.layerPointToLatLng(leaflet.point(center.x, center.y)), {
    icon: leaflet.divIcon({
      className: `oxbow-map-pin${isGroup ? ' oxbow-map-pin-group' : ''}`,
      iconSize: [80, 72],
      iconAnchor: [40, 36],
      html: `<span class="oxbow-pin-dot">${isGroup ? group.length : ''}</span>`,
    }),
    title: isGroup ? `${group.length} spots at this location` : group[0].name,
  }).addTo(layer);
  const popup = document.createElement('div');
  if (isGroup) {
    const heading = document.createElement('strong');
    heading.className = 'popup-name';
    heading.textContent = 'Choose a photo spot';
    popup.append(heading);
    for (const spot of group) {
      const link = document.createElement('a');
      link.className = 'popup-choice';
      link.href = spotLink(baseUrl, spot.spotId);
      link.textContent = spot.name;
      popup.append(link);
    }
  } else {
    const name = document.createElement('strong');
    name.className = 'popup-name';
    name.textContent = group[0].name;
    const link = document.createElement('a');
    link.className = 'popup-action';
    link.href = spotLink(baseUrl, group[0].spotId);
    link.textContent = 'View photographs →';
    popup.append(name, link);
  }
  marker.bindPopup(popup, { maxHeight: 320 });
}

async function showMap(baseUrl, project) {
  $('map-open-app').href = appLink(baseUrl);
  $('map-project-name').textContent = project.name;
  const attribution = $('map-attribution');
  if (new URL(project.tileUrl).hostname === 'tile.openstreetmap.org') {
    const link = document.createElement('a');
    link.href = 'https://www.openstreetmap.org/copyright';
    link.textContent = project.attribution;
    attribution.replaceChildren(link);
  } else {
    attribution.textContent = project.attribution;
  }
  $('map-loading').textContent = 'Loading spots…';
  showView('map-view');
  if (!window.L) throw new Error('The map could not start. Check your connection and reload.');
  const leaflet = window.L;
  const map = leaflet.map('map', { scrollWheelZoom: false, attributionControl: false }).setView([54.5, -2], 5);
  leaflet.tileLayer(project.tileUrl, {
    maxZoom: 18,
    referrerPolicy: 'strict-origin-when-cross-origin',
  }).addTo(map);
  const spots = await getSpots(baseUrl, project);
  $('spot-count').textContent = `${spots.length} ${spots.length === 1 ? 'spot' : 'spots'}`;
  $('map-loading').textContent = spots.length ? 'Tap a marker or choose a spot below' : 'No published spots yet';
  const markerLayer = leaflet.layerGroup().addTo(map);
  const positionOf = (spot) => map.latLngToLayerPoint([spot.latitude, spot.longitude]);
  const renderMarkers = () => {
    markerLayer.clearLayers();
    for (const group of groupSpotsByMarkerOverlap(spots, positionOf)) {
      addMapMarkerGroup(markerLayer, map, leaflet, group, baseUrl);
    }
  };
  map.on('zoomend', renderMarkers);
  const bounds = [];
  for (const spot of spots) {
    bounds.push([spot.latitude, spot.longitude]);
    const item = document.createElement('a');
    item.className = 'spot-list-item';
    item.href = spotLink(baseUrl, spot.spotId);
    const label = document.createElement('span');
    label.textContent = spot.name;
    const arrow = document.createElement('span');
    arrow.textContent = '→';
    item.append(label, arrow);
    $('spot-list').append(item);
  }
  if (bounds.length === 1) map.setView(bounds[0], 15);
  if (bounds.length > 1) map.fitBounds(bounds, { padding: [35, 35], maxZoom: 15 });
  renderMarkers();
  setTimeout(() => map.invalidateSize(), 50);
}

function dateLabel(value) {
  return new Intl.DateTimeFormat(undefined, { day: 'numeric', month: 'short', year: 'numeric' }).format(new Date(value));
}

async function downloadPhoto(baseUrl, project, observation, method = 'original') {
  const path = method === 'original'
    ? `/api/v1/observations/${observation.observationId}/display-image`
    : `/api/v1/observations/${observation.observationId}/stabilised/${method}/image?format=webp`;
  const { response, finish } = await request(
    endpoint(baseUrl, path),
    project.installationId,
    90000,
  );
  let blob;
  try {
    const type = response.headers.get('content-type')?.split(';')[0];
    if (method === 'original' ? type !== 'image/jpeg' : !['image/webp', 'image/png'].includes(type)) {
      throw new Error('Invalid photo format.');
    }
    blob = await readLimited(response, method === 'original' ? maxImageBytes : maxAlignedImageBytes);
  } finally {
    finish();
  }
  const url = URL.createObjectURL(blob);
  try {
    const image = new Image();
    image.src = url;
    await image.decode();
    imageUrls.add(url);
    return url;
  } catch {
    URL.revokeObjectURL(url);
    throw new Error('This photo could not be displayed.');
  }
}

function showPhoto(rows, photos) {
  const value = Number($('photo-slider').value);
  const earlier = Math.floor(value);
  const later = Math.ceil(value);
  const fraction = value - earlier;
  const first = photos[earlier];
  const second = photos[later];
  const base = $('photo-earlier');
  const overlay = $('photo-later');
  if (first) base.src = first;
  else base.removeAttribute('src');
  if (second && later !== earlier) overlay.src = second;
  else overlay.removeAttribute('src');
  overlay.style.opacity = second ? String(fraction) : '0';
  const fallback = first || second;
  $('photo-placeholder').hidden = Boolean(fallback);
  $('photo-placeholder').textContent = fallback ? '' : 'This photograph could not be loaded.';
  const chosen = rows[Math.round(value)];
  $('photo-date').textContent = chosen ? dateLabel(chosen.capturedAt) : '';
  $('photo-number').textContent = `${Math.round(value) + 1} of ${rows.length} photos`;
  $('photo-error').hidden = Boolean(first && (later === earlier || second));
  if (!$('photo-error').hidden) $('photo-error').textContent = 'One photograph could not be loaded. You can still move the slider.';
}

async function showSpot(baseUrl, project, spotId) {
  $('spot-open-app').href = appLink(baseUrl, spotId);
  const body = await getJson(endpoint(baseUrl, `/api/v1/spots/${spotId}`), project.installationId);
  assertIdentity(body.receipt, project);
  const spot = parseSpot({ ...body.metadata, spotId: body.receipt?.spotId }, spotId);
  $('spot-name').textContent = spot.name;
  $('spot-project-name').textContent = project.name;
  $('back-to-map').href = mapLink(baseUrl);
  showView('spot-view');
  const rows = await getHistory(baseUrl, project, spot);
  if (!rows.length) throw new Error('This spot has no published photographs.');
  let alignment;
  try {
    alignment = await getStabilisation(baseUrl, project, spot);
  } catch {
    alignment = { defaultMethod: 'original', ready: new Set() };
    $('alignment-note').textContent = 'Aligned photos are unavailable right now. Showing originals.';
    $('alignment-note').hidden = false;
  }
  const slider = $('photo-slider');
  slider.max = String(rows.length - 1);
  slider.value = '0';
  slider.disabled = true;
  slider.addEventListener('input', () => showPhoto(rows, photos));
  $('photo-number').textContent = `1 of ${rows.length} photos`;
  $('photo-date').textContent = dateLabel(rows[0].capturedAt);
  const photos = Array(rows.length).fill(null);
  let completed = 0;
  let next = 1;
  $('loading-progress').hidden = false;
  $('progress-label').textContent = `Loading photographs · 0 of ${rows.length}`;
  const record = (index, result) => {
    photos[index] = result;
    completed++;
    $('progress-fill').style.width = `${(completed / rows.length) * 100}%`;
    $('progress-label').textContent = `Loading photographs · ${completed} of ${rows.length}`;
    if (index === 0) showPhoto(rows, photos);
  };
  const load = async (index) => {
    const row = rows[index];
    if (alignment.defaultMethod !== 'original' && alignment.ready.has(row.observationId)) {
      try {
        return await downloadPhoto(baseUrl, project, row, alignment.defaultMethod);
      } catch {
        $('alignment-note').textContent = 'Some aligned photos are unavailable. Showing originals where needed.';
        $('alignment-note').hidden = false;
      }
    }
    return downloadPhoto(baseUrl, project, row);
  };
  try {
    record(0, await load(0));
  } catch {
    record(0, null);
  }
  const worker = async () => {
    for (;;) {
      const index = next++;
      if (index >= rows.length) return;
      try {
        record(index, await load(index));
      } catch {
        record(index, null);
      }
    }
  };
  await Promise.all(Array.from({ length: Math.min(4, rows.length - 1) }, worker));
  $('loading-progress').hidden = true;
  slider.disabled = rows.length < 2;
  showPhoto(rows, photos);
}

async function start() {
  if (appInfoUrl) {
    $('app-link').href = appInfoUrl;
    $('app-link').rel = 'noopener noreferrer';
    $('app-link').hidden = false;
  }
  $('project-form').addEventListener('submit', (event) => {
    event.preventDefault();
    location.href = viewerUrl(location.href, $('project-input').value.trim());
  });
  let params;
  try {
    params = parseViewerUrl(location.href);
  } catch (error) {
    showStatus('Check this link', error.message, true);
    return;
  }
  if (!params.projectUrl) {
    showView('intro');
    return;
  }
  const { projectUrl, spotId } = params;
  showStatus('Opening project…', 'Connecting to this project.');
  try {
    const project = parseProject(await getJson(endpoint(projectUrl, '/api/v1/project')));
    document.title = `${project.name} · Oxbow`;
    if (spotId) await showSpot(projectUrl, project, spotId);
    else await showMap(projectUrl, project);
  } catch (error) {
    console.error('Project view failed:', error);
    const message = error instanceof TypeError
      ? 'Could not connect to this project. Check its URL and that its backend supports web viewing.'
      : error.message || 'Check the project address and try again.';
    showStatus(
      spotId ? 'Could not open this spot' : 'Could not open this project',
      message,
      true,
      spotId ? mapLink(projectUrl) : null,
    );
  }
}

window.addEventListener('pagehide', () => {
  for (const url of imageUrls) URL.revokeObjectURL(url);
});

start();
