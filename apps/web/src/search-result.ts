import type { PlaceKind } from './places.ts';
import type { PlaceInfo } from './kante-api.ts';

export interface SearchIcon {
  color: string;
  fg?: string;
  svg: string;
}
export type SearchKind = PlaceKind | 'address' | 'city' | 'postcode' | 'water' | 'place';
export type SwisstopoOrigin = 'address' | 'gazetteer' | 'zipcode' | 'gg25';
export type SearchOrigin = SwisstopoOrigin | 'kante' | 'place' | 'pin';
export type LngLatFirst = readonly [lng: number, lat: number, ...rest: unknown[]];
export interface SearchResult {
  title: string;
  subtitle: string;
  kind: SearchKind;
  origin: SearchOrigin;
  lngLat: LngLat;
  distance?: number | null;
  prominence?: number;
  icon?: SearchIcon;
  source?: 'osm';
  kanteId?: string;
  photo?: string;
  photoIsLogo?: boolean;
  info?: PlaceInfo;
  id?: string;
  unnamed?: boolean;
  destinationPlace?: boolean;
  category?: string;
  address?: string;
  openNow?: boolean | null;
  openText?: string;
}
