// For the tests (test_train_formation.mts, test_coach_plan.mts): a formation made up in the shape of the Train
// Formation Service's own answer (formations_full, v2), turned into the engine's Formation as the engine passes it
// on (GetFormation; kante/engine/crates/server/src/formation.rs parse(), which this follows field for field). The
// page itself only ever gets the engine's Formation: the service needs a key, which stays on the server.
import { create } from '@bufbuild/protobuf';
import { FormationSchema, type Formation } from '../src/gen/kante/v1/engine_pb.js';

// The parts of formations_full (v2) read here (its OpenAPI description, openTdataCH/api-explorer).
interface FStop { uic?: number | string; name?: string }
interface FVehicleAt { stopPoint?: FStop; sectors?: string; track?: string }
interface FVehicle {
  position?: number;
  number?: number | null;
  vehicleIdentifier?: { typeCodeName?: string; evn?: string };
  formationVehicleAtScheduledStops?: FVehicleAt[];
  vehicleProperties?: {
    fromStop?: FStop; toStop?: FStop;
    length?: number; number1class?: number; number2class?: number; numberRestaurantSpace?: number; numberBeds?: number;
    bikePlatform?: boolean; numberBikeHooks?: number; lowFloorTrolley?: boolean; closed?: boolean; trolleyStatus?: string;
    accessibilityProperties?: { numberWheelchairSpaces?: number };
    pictoProperties?: { wheelchairPicto?: boolean; bikePicto?: boolean; strollerPicto?: boolean; familyZonePicto?: boolean; businessZonePicto?: boolean };
  };
}
interface FAtStop {
  scheduledStop?: { stopPoint?: FStop; stopType?: string };
  formationShort?: { formationShortString?: string; vehicleGoals?: { fromVehicleAtPosition?: number; toVehicleAtPosition?: number; destinationStopPoint?: FStop }[] };
}
export interface FormationAnswer {
  trainMetaInformation?: { runs?: string };
  formationsAtScheduledStops?: FAtStop[];
  formations?: { formationVehicles?: FVehicle[] }[];
}

/** The service's answer as the engine passes it on (GetFormation; kante/engine/crates/server/src/formation.rs
 *  parse(), which this follows field for field). */
export function fromService(json: FormationAnswer): Formation {
  const num = (v: unknown) => { const n = typeof v === 'string' ? Number(v.trim()) : typeof v === 'number' ? v : NaN; return Number.isFinite(n) ? n : 0; };
  const uint = (v: unknown) => Math.max(0, Math.floor(num(v)));
  const text = (v: unknown) => (typeof v === 'string' ? v : typeof v === 'number' ? String(v) : '');
  return create(FormationSchema, {
    stops: (json.formationsAtScheduledStops || []).map((f) => ({
      uic: text(f.scheduledStop?.stopPoint?.uic),
      goals: (f.formationShort?.vehicleGoals || []).map((g) => ({
        fromPosition: uint(g.fromVehicleAtPosition), toPosition: uint(g.toVehicleAtPosition), destination: text(g.destinationStopPoint?.name),
      })),
    })),
    vehicles: (json.formations || []).flatMap((f) => f.formationVehicles || []).map((x) => {
      const p = x.vehicleProperties || {}, pic = p.pictoProperties || {};
      return {
        position: uint(x.position), number: uint(x.number) || undefined,
        typeCode: text(x.vehicleIdentifier?.typeCodeName), evn: text(x.vehicleIdentifier?.evn),
        stops: (x.formationVehicleAtScheduledStops || []).map((a) => ({ uic: text(a.stopPoint?.uic), sectors: text(a.sectors) })),
        fromUic: text(p.fromStop?.uic), toUic: text(p.toStop?.uic), lengthM: num(p.length),
        seatsFirst: uint(p.number1class), seatsSecond: uint(p.number2class), restaurantPlaces: uint(p.numberRestaurantSpace), beds: uint(p.numberBeds),
        bikePlatform: !!p.bikePlatform, bikeHooks: uint(p.numberBikeHooks), lowFloor: !!p.lowFloorTrolley, closed: !!p.closed,
        status: text(p.trolleyStatus), wheelchairSpaces: uint(p.accessibilityProperties?.numberWheelchairSpaces),
        wheelchair: !!pic.wheelchairPicto, bike: !!pic.bikePicto, stroller: !!pic.strollerPicto, family: !!pic.familyZonePicto, business: !!pic.businessZonePicto,
      };
    }),
  });
}
