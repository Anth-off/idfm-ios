// Fond de carte sombre aux couleurs de l'app (tuiles vectorielles OpenStreetMap d'OpenFreeMap, sans clé) :
// discret, pour que les lignes du trajet ressortent, comme la carte de l'app iPhone.
import type { StyleSpecification, ExpressionSpecification, FilterSpecification } from 'maplibre-gl';

const C = {
  background: '#12161d',
  water: '#0c1a26',
  waterLine: '#0f2130',
  park: '#11201b',
  wood: '#101d19',
  residential: '#141920',
  building: '#181d26',
  buildingOutline: '#1e2430',
  minor: '#1c212b',
  minorCasing: '#151920',
  major: '#262c37',
  majorCasing: '#1a1f28',
  motorway: '#2c3340',
  rail: '#2a303c',
  path: '#1f2530',
  label: '#7c8594',
  labelStrong: '#a3acb9',
  halo: '#0e1116',
};

const lines: FilterSpecification = ['match', ['geometry-type'], ['LineString', 'MultiLineString'], true, false];
const polygons: FilterSpecification = ['match', ['geometry-type'], ['Polygon', 'MultiPolygon'], true, false];
const width = (stops: [number, number][], base = 1.5): ExpressionSpecification =>
  ['interpolate', ['exponential', base], ['zoom'], ...stops.flat()] as ExpressionSpecification;
const name: ExpressionSpecification = ['coalesce', ['get', 'name:fr'], ['get', 'name:latin'], ['get', 'name']];

export const mapStyle: StyleSpecification = {
  version: 8,
  name: 'Mon Réseau IDF',
  glyphs: 'https://tiles.openfreemap.org/fonts/{fontstack}/{range}.pbf',
  sources: {
    openmaptiles: {
      type: 'vector',
      url: 'https://tiles.openfreemap.org/planet',
      attribution: '<a href="https://openfreemap.org" target="_blank" rel="noopener">OpenFreeMap</a> · <a href="https://www.openmaptiles.org/" target="_blank" rel="noopener">© OpenMapTiles</a> · <a href="https://www.openstreetmap.org/copyright" target="_blank" rel="noopener">© OpenStreetMap</a>',
    },
  },
  layers: [
    { id: 'background', type: 'background', paint: { 'background-color': C.background } },
    { id: 'residential', type: 'fill', source: 'openmaptiles', 'source-layer': 'landuse', filter: ['all', polygons, ['==', ['get', 'class'], 'residential']], paint: { 'fill-color': C.residential, 'fill-opacity': 0.6 } },
    { id: 'wood', type: 'fill', source: 'openmaptiles', 'source-layer': 'landcover', filter: ['all', polygons, ['match', ['get', 'class'], ['wood', 'grass', 'farmland'], true, false]], paint: { 'fill-color': C.wood, 'fill-opacity': 0.7 } },
    { id: 'park', type: 'fill', source: 'openmaptiles', 'source-layer': 'park', filter: polygons, paint: { 'fill-color': C.park, 'fill-opacity': 0.8 } },
    { id: 'park-landuse', type: 'fill', source: 'openmaptiles', 'source-layer': 'landuse', filter: ['all', polygons, ['match', ['get', 'class'], ['park', 'cemetery', 'pitch', 'stadium'], true, false]], paint: { 'fill-color': C.park, 'fill-opacity': 0.6 } },
    { id: 'water', type: 'fill', source: 'openmaptiles', 'source-layer': 'water', filter: ['all', polygons, ['!=', ['get', 'brunnel'], 'tunnel']], paint: { 'fill-color': C.water } },
    { id: 'waterway', type: 'line', source: 'openmaptiles', 'source-layer': 'waterway', filter: lines, paint: { 'line-color': C.waterLine, 'line-width': width([[10, 0.5], [18, 4]]) } },
    { id: 'building', type: 'fill', source: 'openmaptiles', 'source-layer': 'building', minzoom: 14, filter: polygons, paint: { 'fill-color': C.building, 'fill-outline-color': C.buildingOutline, 'fill-opacity': ['interpolate', ['linear'], ['zoom'], 14, 0, 15, 1] } },
    { id: 'path', type: 'line', source: 'openmaptiles', 'source-layer': 'transportation', minzoom: 15, filter: ['all', lines, ['match', ['get', 'class'], ['path', 'track'], true, false]], paint: { 'line-color': C.path, 'line-dasharray': [1.5, 1.5], 'line-width': width([[15, 0.8], [20, 3]]) } },
    { id: 'minor-casing', type: 'line', source: 'openmaptiles', 'source-layer': 'transportation', minzoom: 13, filter: ['all', lines, ['match', ['get', 'class'], ['minor', 'service'], true, false]], layout: { 'line-cap': 'round', 'line-join': 'round' }, paint: { 'line-color': C.minorCasing, 'line-width': width([[13, 2], [20, 24]]) } },
    { id: 'minor', type: 'line', source: 'openmaptiles', 'source-layer': 'transportation', minzoom: 12, filter: ['all', lines, ['match', ['get', 'class'], ['minor', 'service'], true, false]], layout: { 'line-cap': 'round', 'line-join': 'round' }, paint: { 'line-color': C.minor, 'line-width': width([[12, 0.6], [20, 20]]) } },
    { id: 'major-casing', type: 'line', source: 'openmaptiles', 'source-layer': 'transportation', minzoom: 10, filter: ['all', lines, ['match', ['get', 'class'], ['primary', 'secondary', 'tertiary', 'trunk'], true, false]], layout: { 'line-cap': 'round', 'line-join': 'round' }, paint: { 'line-color': C.majorCasing, 'line-width': width([[10, 2], [20, 30]]) } },
    { id: 'major', type: 'line', source: 'openmaptiles', 'source-layer': 'transportation', minzoom: 8, filter: ['all', lines, ['match', ['get', 'class'], ['primary', 'secondary', 'tertiary', 'trunk'], true, false]], layout: { 'line-cap': 'round', 'line-join': 'round' }, paint: { 'line-color': C.major, 'line-width': width([[8, 0.5], [20, 26]]) } },
    { id: 'motorway', type: 'line', source: 'openmaptiles', 'source-layer': 'transportation', minzoom: 6, filter: ['all', lines, ['==', ['get', 'class'], 'motorway']], layout: { 'line-cap': 'round', 'line-join': 'round' }, paint: { 'line-color': C.motorway, 'line-width': width([[6, 0.8], [20, 30]]) } },
    { id: 'rail', type: 'line', source: 'openmaptiles', 'source-layer': 'transportation', minzoom: 11, filter: ['all', lines, ['match', ['get', 'class'], ['rail', 'transit'], true, false], ['!=', ['get', 'brunnel'], 'tunnel']], paint: { 'line-color': C.rail, 'line-width': width([[11, 0.6], [18, 3]]) } },
    { id: 'water-name', type: 'symbol', source: 'openmaptiles', 'source-layer': 'water_name', minzoom: 13, filter: lines, layout: { 'text-field': name, 'text-font': ['Noto Sans Italic'], 'text-size': 12, 'symbol-placement': 'line' }, paint: { 'text-color': '#3d5a73', 'text-halo-color': C.halo, 'text-halo-width': 1 } },
    { id: 'road-name', type: 'symbol', source: 'openmaptiles', 'source-layer': 'transportation_name', minzoom: 15, filter: ['all', lines, ['match', ['get', 'class'], ['primary', 'secondary', 'tertiary', 'minor', 'trunk'], true, false]], layout: { 'text-field': name, 'text-font': ['Noto Sans Regular'], 'text-size': width([[15, 10], [19, 13]], 1.2), 'symbol-placement': 'line', 'text-max-angle': 30 }, paint: { 'text-color': C.label, 'text-halo-color': C.halo, 'text-halo-width': 1.2 } },
    { id: 'place-small', type: 'symbol', source: 'openmaptiles', 'source-layer': 'place', minzoom: 12, filter: ['match', ['get', 'class'], ['neighbourhood', 'quarter', 'hamlet'], true, false], layout: { 'text-field': name, 'text-font': ['Noto Sans Regular'], 'text-size': 11, 'text-transform': 'uppercase', 'text-letter-spacing': 0.08, 'text-max-width': 8 }, paint: { 'text-color': C.label, 'text-halo-color': C.halo, 'text-halo-width': 1.2 } },
    { id: 'place-suburb', type: 'symbol', source: 'openmaptiles', 'source-layer': 'place', minzoom: 10, filter: ['match', ['get', 'class'], ['suburb', 'village'], true, false], layout: { 'text-field': name, 'text-font': ['Noto Sans Regular'], 'text-size': width([[10, 11], [15, 13]], 1.2), 'text-max-width': 8 }, paint: { 'text-color': C.label, 'text-halo-color': C.halo, 'text-halo-width': 1.2 } },
    { id: 'place-town', type: 'symbol', source: 'openmaptiles', 'source-layer': 'place', minzoom: 8, filter: ['match', ['get', 'class'], ['town', 'city'], true, false], layout: { 'text-field': name, 'text-font': ['Noto Sans Bold'], 'text-size': width([[8, 11], [14, 16]], 1.2), 'text-max-width': 8 }, paint: { 'text-color': C.labelStrong, 'text-halo-color': C.halo, 'text-halo-width': 1.4 } },
  ],
};
