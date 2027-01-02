from google.protobuf.internal import containers as _containers
from google.protobuf.internal import enum_type_wrapper as _enum_type_wrapper
from google.protobuf import descriptor as _descriptor
from google.protobuf import message as _message
from typing import ClassVar as _ClassVar, Iterable as _Iterable, Mapping as _Mapping, Optional as _Optional, Union as _Union

ALERT_KIND_CANCELLED: AlertKind
ALERT_KIND_DELAY: AlertKind
ALERT_KIND_LONG_WALK: AlertKind
ALERT_KIND_MISSED_CONNECTION: AlertKind
ALERT_KIND_OTHER: AlertKind
ALERT_KIND_PLATFORM_CHANGE: AlertKind
ALERT_KIND_TIGHT_CHANGE: AlertKind
ALERT_KIND_UNSPECIFIED: AlertKind
ALERT_SEVERITY_INFO: AlertSeverity
ALERT_SEVERITY_SEVERE: AlertSeverity
ALERT_SEVERITY_UNSPECIFIED: AlertSeverity
ALERT_SEVERITY_WARNING: AlertSeverity
BASIS_FORECAST: Basis
BASIS_OBSERVED_STOP: Basis
BASIS_TIMETABLE: Basis
BASIS_UNSPECIFIED: Basis
BIKES_ALLOWED: Bikes
BIKES_NONE: Bikes
BIKES_RESERVATION: Bikes
BIKES_UNSPECIFIED: Bikes
BOUND_AWAY: Bound
BOUND_OTHER_WAY: Bound
BOUND_TOWARDS: Bound
BOUND_UNSPECIFIED: Bound
BOUND_WITH_YOU: Bound
BOUND_YOUR_WAY: Bound
CHANGE_LEVEL_MISSED: ChangeLevel
CHANGE_LEVEL_OK: ChangeLevel
CHANGE_LEVEL_TIGHT: ChangeLevel
CHANGE_LEVEL_UNSPECIFIED: ChangeLevel
COMPASS_E: Compass
COMPASS_N: Compass
COMPASS_NE: Compass
COMPASS_NW: Compass
COMPASS_S: Compass
COMPASS_SE: Compass
COMPASS_SW: Compass
COMPASS_UNSPECIFIED: Compass
COMPASS_W: Compass
COVER_KIND_ARCADE: CoverKind
COVER_KIND_INDOORS: CoverKind
COVER_KIND_PASSAGE: CoverKind
COVER_KIND_UNDERPASS: CoverKind
COVER_KIND_UNSPECIFIED: CoverKind
DESCRIPTOR: _descriptor.FileDescriptor
DOOR_KIND_ADDRESS: DoorKind
DOOR_KIND_EMERGENCY: DoorKind
DOOR_KIND_EXIT: DoorKind
DOOR_KIND_GARAGE: DoorKind
DOOR_KIND_HOME: DoorKind
DOOR_KIND_MAIN: DoorKind
DOOR_KIND_PRIVATE: DoorKind
DOOR_KIND_SERVICE: DoorKind
DOOR_KIND_SHOP: DoorKind
DOOR_KIND_STAIRCASE: DoorKind
DOOR_KIND_UNSPECIFIED: DoorKind
DOOR_KIND_YES: DoorKind
DUE_STATE_APPROACHING: DueState
DUE_STATE_AT_STOP: DueState
DUE_STATE_DEPARTED: DueState
DUE_STATE_UNSPECIFIED: DueState
FEED_GTFS_RT: Feed
FEED_SIRI_ET: Feed
FEED_UNSPECIFIED: Feed
HILLS_AVOID: Hills
HILLS_IGNORE: Hills
HILLS_NORMAL: Hills
HILLS_UNSPECIFIED: Hills
IDENTIFY_RESULT_AMBIGUOUS: IdentifyResult
IDENTIFY_RESULT_MATCH: IdentifyResult
IDENTIFY_RESULT_NONE: IdentifyResult
IDENTIFY_RESULT_UNSPECIFIED: IdentifyResult
LINE_EVIDENCE_CONFUSABLE: LineEvidence
LINE_EVIDENCE_EXACT: LineEvidence
LINE_EVIDENCE_UNSEEN: LineEvidence
LINE_EVIDENCE_UNSPECIFIED: LineEvidence
LIVE_SOURCE_GTFS_RT: LiveSource
LIVE_SOURCE_SIRI_ET: LiveSource
LIVE_SOURCE_SIRI_ET_AND_GTFS_RT: LiveSource
LIVE_SOURCE_UNSPECIFIED: LiveSource
LIVE_STATE_OBSERVED: LiveState
LIVE_STATE_PREDICTED: LiveState
LIVE_STATE_STALE: LiveState
LIVE_STATE_TIMETABLE: LiveState
LIVE_STATE_UNSPECIFIED: LiveState
MATCH_REASON_AMBIGUOUS: MatchReason
MATCH_REASON_NONE: MatchReason
MATCH_REASON_UNIQUE: MatchReason
MATCH_REASON_UNSPECIFIED: MatchReason
MODE_BOAT: Mode
MODE_BUS: Mode
MODE_CABLEWAY: Mode
MODE_FUNICULAR: Mode
MODE_LIFT: Mode
MODE_METRO: Mode
MODE_ON_DEMAND: Mode
MODE_OTHER: Mode
MODE_RACK: Mode
MODE_RAIL: Mode
MODE_TRAM: Mode
MODE_UNSPECIFIED: Mode
OBSERVED_KIND_ARR: ObservedKind
OBSERVED_KIND_ARR_AND_DEP: ObservedKind
OBSERVED_KIND_DEP: ObservedKind
OBSERVED_KIND_UNSPECIFIED: ObservedKind
OCCUPANCY_LEVEL_HIGH: OccupancyLevel
OCCUPANCY_LEVEL_LOW: OccupancyLevel
OCCUPANCY_LEVEL_MEDIUM: OccupancyLevel
OCCUPANCY_LEVEL_UNSPECIFIED: OccupancyLevel
PLACE_KIND_ADDRESS: PlaceKind
PLACE_KIND_COORD: PlaceKind
PLACE_KIND_POI: PlaceKind
PLACE_KIND_STATION: PlaceKind
PLACE_KIND_UNSPECIFIED: PlaceKind
POSITION_STATE_AT: PositionState
POSITION_STATE_BEFORE_START: PositionState
POSITION_STATE_BETWEEN: PositionState
POSITION_STATE_ENDED: PositionState
POSITION_STATE_UNSPECIFIED: PositionState
QUAY_ACCESS_ASSISTED: QuayAccess
QUAY_ACCESS_ASSISTED_ON_NOTICE: QuayAccess
QUAY_ACCESS_AUTONOMOUS: QuayAccess
QUAY_ACCESS_NOT_ACCESSIBLE: QuayAccess
QUAY_ACCESS_UNSPECIFIED: QuayAccess
QUAY_NOUN_BAY: QuayNoun
QUAY_NOUN_EDGE: QuayNoun
QUAY_NOUN_PIER: QuayNoun
QUAY_NOUN_STOP: QuayNoun
QUAY_NOUN_TRACK: QuayNoun
QUAY_NOUN_UNSPECIFIED: QuayNoun
QUAY_PRECISION_EDGE: QuayPrecision
QUAY_PRECISION_EDGE_AT_STATION: QuayPrecision
QUAY_PRECISION_STATION: QuayPrecision
QUAY_PRECISION_UNSPECIFIED: QuayPrecision
REACH_VIA_DOOR: ReachVia
REACH_VIA_LINE: ReachVia
REACH_VIA_POINT: ReachVia
REACH_VIA_STATION: ReachVia
REACH_VIA_UNSPECIFIED: ReachVia
SIDE_OF_RAIL_TRACK: SideOf
SIDE_OF_ROAD: SideOf
SIDE_OF_TRAM_TRACK: SideOf
SIDE_OF_UNSPECIFIED: SideOf
STAIRS_AVOID: Stairs
STAIRS_NEVER: Stairs
STAIRS_OK: Stairs
STAIRS_UNSPECIFIED: Stairs
STOP_COVER_INDOORS: StopCover
STOP_COVER_OPEN: StopCover
STOP_COVER_ROOF: StopCover
STOP_COVER_UNDERGROUND: StopCover
STOP_COVER_UNSPECIFIED: StopCover
WALK_KIND_ACCESS: WalkKind
WALK_KIND_DIRECT: WalkKind
WALK_KIND_EGRESS: WalkKind
WALK_KIND_FROM_VIA: WalkKind
WALK_KIND_TO_VIA: WalkKind
WALK_KIND_TRANSFER: WalkKind
WALK_KIND_UNSPECIFIED: WalkKind
WALK_STEP_KIND_ARRIVE: WalkStepKind
WALK_STEP_KIND_CROSS: WalkStepKind
WALK_STEP_KIND_DEPART: WalkStepKind
WALK_STEP_KIND_ENTER: WalkStepKind
WALK_STEP_KIND_ESCALATOR_DOWN: WalkStepKind
WALK_STEP_KIND_ESCALATOR_UP: WalkStepKind
WALK_STEP_KIND_EXIT: WalkStepKind
WALK_STEP_KIND_LIFT: WalkStepKind
WALK_STEP_KIND_PLATFORM: WalkStepKind
WALK_STEP_KIND_RAMP_DOWN: WalkStepKind
WALK_STEP_KIND_RAMP_UP: WalkStepKind
WALK_STEP_KIND_STAIRS_DOWN: WalkStepKind
WALK_STEP_KIND_STAIRS_UP: WalkStepKind
WALK_STEP_KIND_UNSPECIFIED: WalkStepKind
WALK_STEP_KIND_WALK: WalkStepKind
WHEELCHAIR_LIMITED: Wheelchair
WHEELCHAIR_NO: Wheelchair
WHEELCHAIR_UNSPECIFIED: Wheelchair
WHEELCHAIR_YES: Wheelchair

class AboardPick(_message.Message):
    __slots__ = ["bound", "last_seq", "metres", "next_seq", "next_stop", "trip"]
    BOUND_FIELD_NUMBER: _ClassVar[int]
    LAST_SEQ_FIELD_NUMBER: _ClassVar[int]
    METRES_FIELD_NUMBER: _ClassVar[int]
    NEXT_SEQ_FIELD_NUMBER: _ClassVar[int]
    NEXT_STOP_FIELD_NUMBER: _ClassVar[int]
    TRIP_FIELD_NUMBER: _ClassVar[int]
    bound: Bound
    last_seq: int
    metres: int
    next_seq: int
    next_stop: str
    trip: Trip
    def __init__(self, trip: _Optional[_Union[Trip, _Mapping]] = ..., last_seq: _Optional[int] = ..., next_seq: _Optional[int] = ..., next_stop: _Optional[str] = ..., metres: _Optional[int] = ..., bound: _Optional[_Union[Bound, str]] = ...) -> None: ...

class AboardRequest(_message.Message):
    __slots__ = ["after_seq", "fixes", "service_date", "t", "to", "trip_id"]
    AFTER_SEQ_FIELD_NUMBER: _ClassVar[int]
    FIXES_FIELD_NUMBER: _ClassVar[int]
    SERVICE_DATE_FIELD_NUMBER: _ClassVar[int]
    TO_FIELD_NUMBER: _ClassVar[int]
    TRIP_ID_FIELD_NUMBER: _ClassVar[int]
    T_FIELD_NUMBER: _ClassVar[int]
    after_seq: int
    fixes: _containers.RepeatedCompositeFieldContainer[PositionFix]
    service_date: str
    t: int
    to: Coord
    trip_id: str
    def __init__(self, fixes: _Optional[_Iterable[_Union[PositionFix, _Mapping]]] = ..., to: _Optional[_Union[Coord, _Mapping]] = ..., t: _Optional[int] = ..., trip_id: _Optional[str] = ..., service_date: _Optional[str] = ..., after_seq: _Optional[int] = ...) -> None: ...

class AboardResponse(_message.Message):
    __slots__ = ["picks", "unplaced", "walks"]
    PICKS_FIELD_NUMBER: _ClassVar[int]
    UNPLACED_FIELD_NUMBER: _ClassVar[int]
    WALKS_FIELD_NUMBER: _ClassVar[int]
    picks: _containers.RepeatedCompositeFieldContainer[AboardPick]
    unplaced: bool
    walks: bool
    def __init__(self, picks: _Optional[_Iterable[_Union[AboardPick, _Mapping]]] = ..., walks: bool = ..., unplaced: bool = ...) -> None: ...

class AroundRequest(_message.Message):
    __slots__ = ["center", "half_m", "heading", "t"]
    CENTER_FIELD_NUMBER: _ClassVar[int]
    HALF_M_FIELD_NUMBER: _ClassVar[int]
    HEADING_FIELD_NUMBER: _ClassVar[int]
    T_FIELD_NUMBER: _ClassVar[int]
    center: Coord
    half_m: int
    heading: float
    t: int
    def __init__(self, center: _Optional[_Union[Coord, _Mapping]] = ..., half_m: _Optional[int] = ..., heading: _Optional[float] = ..., t: _Optional[int] = ...) -> None: ...

class AroundResponse(_message.Message):
    __slots__ = ["known", "trips"]
    KNOWN_FIELD_NUMBER: _ClassVar[int]
    TRIPS_FIELD_NUMBER: _ClassVar[int]
    known: str
    trips: _containers.RepeatedCompositeFieldContainer[Trip]
    def __init__(self, trips: _Optional[_Iterable[_Union[Trip, _Mapping]]] = ..., known: _Optional[str] = ...) -> None: ...

class BBox(_message.Message):
    __slots__ = ["north_east", "south_west"]
    NORTH_EAST_FIELD_NUMBER: _ClassVar[int]
    SOUTH_WEST_FIELD_NUMBER: _ClassVar[int]
    north_east: Coord
    south_west: Coord
    def __init__(self, south_west: _Optional[_Union[Coord, _Mapping]] = ..., north_east: _Optional[_Union[Coord, _Mapping]] = ...) -> None: ...

class ChangeStop(_message.Message):
    __slots__ = ["alight", "board", "planned", "spare_s", "walk_s"]
    ALIGHT_FIELD_NUMBER: _ClassVar[int]
    BOARD_FIELD_NUMBER: _ClassVar[int]
    PLANNED_FIELD_NUMBER: _ClassVar[int]
    SPARE_S_FIELD_NUMBER: _ClassVar[int]
    WALK_S_FIELD_NUMBER: _ClassVar[int]
    alight: StopCall
    board: StopCall
    planned: bool
    spare_s: int
    walk_s: int
    def __init__(self, alight: _Optional[_Union[StopCall, _Mapping]] = ..., board: _Optional[_Union[StopCall, _Mapping]] = ..., walk_s: _Optional[int] = ..., spare_s: _Optional[int] = ..., planned: bool = ...) -> None: ...

class Choice(_message.Message):
    __slots__ = ["best", "changes", "offers", "ranked", "wanted"]
    BEST_FIELD_NUMBER: _ClassVar[int]
    CHANGES_FIELD_NUMBER: _ClassVar[int]
    OFFERS_FIELD_NUMBER: _ClassVar[int]
    RANKED_FIELD_NUMBER: _ClassVar[int]
    WANTED_FIELD_NUMBER: _ClassVar[int]
    best: str
    changes: _containers.RepeatedCompositeFieldContainer[WantedChange]
    offers: _containers.RepeatedCompositeFieldContainer[Offer]
    ranked: bool
    wanted: str
    def __init__(self, offers: _Optional[_Iterable[_Union[Offer, _Mapping]]] = ..., best: _Optional[str] = ..., wanted: _Optional[str] = ..., changes: _Optional[_Iterable[_Union[WantedChange, _Mapping]]] = ..., ranked: bool = ...) -> None: ...

class Choose(_message.Message):
    __slots__ = ["after_seq", "fewer_changes", "flatter", "less_outside", "less_walking", "shown", "strict_walk", "wanted", "window_s"]
    AFTER_SEQ_FIELD_NUMBER: _ClassVar[int]
    FEWER_CHANGES_FIELD_NUMBER: _ClassVar[int]
    FLATTER_FIELD_NUMBER: _ClassVar[int]
    LESS_OUTSIDE_FIELD_NUMBER: _ClassVar[int]
    LESS_WALKING_FIELD_NUMBER: _ClassVar[int]
    SHOWN_FIELD_NUMBER: _ClassVar[int]
    STRICT_WALK_FIELD_NUMBER: _ClassVar[int]
    WANTED_FIELD_NUMBER: _ClassVar[int]
    WINDOW_S_FIELD_NUMBER: _ClassVar[int]
    after_seq: int
    fewer_changes: bool
    flatter: bool
    less_outside: bool
    less_walking: bool
    shown: Choice
    strict_walk: bool
    wanted: Wanted
    window_s: int
    def __init__(self, less_outside: bool = ..., wanted: _Optional[_Union[Wanted, _Mapping]] = ..., shown: _Optional[_Union[Choice, _Mapping]] = ..., after_seq: _Optional[int] = ..., window_s: _Optional[int] = ..., less_walking: bool = ..., flatter: bool = ..., fewer_changes: bool = ..., strict_walk: bool = ...) -> None: ...

class Coord(_message.Message):
    __slots__ = ["lat_e7", "lon_e7"]
    LAT_E7_FIELD_NUMBER: _ClassVar[int]
    LON_E7_FIELD_NUMBER: _ClassVar[int]
    lat_e7: int
    lon_e7: int
    def __init__(self, lat_e7: _Optional[int] = ..., lon_e7: _Optional[int] = ...) -> None: ...

class Counts(_message.Message):
    __slots__ = ["doors", "quays", "register_doors", "sloped_edges", "stations", "trips", "walk_edges"]
    DOORS_FIELD_NUMBER: _ClassVar[int]
    QUAYS_FIELD_NUMBER: _ClassVar[int]
    REGISTER_DOORS_FIELD_NUMBER: _ClassVar[int]
    SLOPED_EDGES_FIELD_NUMBER: _ClassVar[int]
    STATIONS_FIELD_NUMBER: _ClassVar[int]
    TRIPS_FIELD_NUMBER: _ClassVar[int]
    WALK_EDGES_FIELD_NUMBER: _ClassVar[int]
    doors: int
    quays: int
    register_doors: int
    sloped_edges: int
    stations: int
    trips: int
    walk_edges: int
    def __init__(self, stations: _Optional[int] = ..., quays: _Optional[int] = ..., trips: _Optional[int] = ..., walk_edges: _Optional[int] = ..., doors: _Optional[int] = ..., register_doors: _Optional[int] = ..., sloped_edges: _Optional[int] = ...) -> None: ...

class Covered(_message.Message):
    __slots__ = ["kind", "to"]
    FROM_FIELD_NUMBER: _ClassVar[int]
    KIND_FIELD_NUMBER: _ClassVar[int]
    TO_FIELD_NUMBER: _ClassVar[int]
    kind: CoverKind
    to: int
    def __init__(self, kind: _Optional[_Union[CoverKind, str]] = ..., to: _Optional[int] = ..., **kwargs) -> None: ...

class Departure(_message.Message):
    __slots__ = ["aimed_dep", "bearing", "cancelled", "dep", "headsign", "headway_s", "line", "live", "number", "planned_label", "quay_id", "seq", "service_date", "towards", "trip_id"]
    AIMED_DEP_FIELD_NUMBER: _ClassVar[int]
    BEARING_FIELD_NUMBER: _ClassVar[int]
    CANCELLED_FIELD_NUMBER: _ClassVar[int]
    DEP_FIELD_NUMBER: _ClassVar[int]
    HEADSIGN_FIELD_NUMBER: _ClassVar[int]
    HEADWAY_S_FIELD_NUMBER: _ClassVar[int]
    LINE_FIELD_NUMBER: _ClassVar[int]
    LIVE_FIELD_NUMBER: _ClassVar[int]
    NUMBER_FIELD_NUMBER: _ClassVar[int]
    PLANNED_LABEL_FIELD_NUMBER: _ClassVar[int]
    QUAY_ID_FIELD_NUMBER: _ClassVar[int]
    SEQ_FIELD_NUMBER: _ClassVar[int]
    SERVICE_DATE_FIELD_NUMBER: _ClassVar[int]
    TOWARDS_FIELD_NUMBER: _ClassVar[int]
    TRIP_ID_FIELD_NUMBER: _ClassVar[int]
    aimed_dep: int
    bearing: float
    cancelled: bool
    dep: int
    headsign: str
    headway_s: int
    line: Line
    live: bool
    number: str
    planned_label: str
    quay_id: str
    seq: int
    service_date: str
    towards: str
    trip_id: str
    def __init__(self, line: _Optional[_Union[Line, _Mapping]] = ..., headsign: _Optional[str] = ..., number: _Optional[str] = ..., trip_id: _Optional[str] = ..., service_date: _Optional[str] = ..., seq: _Optional[int] = ..., dep: _Optional[int] = ..., aimed_dep: _Optional[int] = ..., live: bool = ..., cancelled: bool = ..., quay_id: _Optional[str] = ..., planned_label: _Optional[str] = ..., towards: _Optional[str] = ..., bearing: _Optional[float] = ..., headway_s: _Optional[int] = ...) -> None: ...

class DeparturesRequest(_message.Message):
    __slots__ = ["limit", "quay", "station", "time", "top_up"]
    LIMIT_FIELD_NUMBER: _ClassVar[int]
    QUAY_FIELD_NUMBER: _ClassVar[int]
    STATION_FIELD_NUMBER: _ClassVar[int]
    TIME_FIELD_NUMBER: _ClassVar[int]
    TOP_UP_FIELD_NUMBER: _ClassVar[int]
    limit: int
    quay: str
    station: str
    time: int
    top_up: int
    def __init__(self, station: _Optional[str] = ..., quay: _Optional[str] = ..., time: _Optional[int] = ..., limit: _Optional[int] = ..., top_up: _Optional[int] = ...) -> None: ...

class DeparturesResponse(_message.Message):
    __slots__ = ["departures", "quays", "realtime", "station", "top_ups"]
    DEPARTURES_FIELD_NUMBER: _ClassVar[int]
    QUAYS_FIELD_NUMBER: _ClassVar[int]
    REALTIME_FIELD_NUMBER: _ClassVar[int]
    STATION_FIELD_NUMBER: _ClassVar[int]
    TOP_UPS_FIELD_NUMBER: _ClassVar[int]
    departures: _containers.RepeatedCompositeFieldContainer[Departure]
    quays: _containers.RepeatedCompositeFieldContainer[Quay]
    realtime: bool
    station: Place
    top_ups: _containers.RepeatedCompositeFieldContainer[QuayDepartures]
    def __init__(self, station: _Optional[_Union[Place, _Mapping]] = ..., quays: _Optional[_Iterable[_Union[Quay, _Mapping]]] = ..., departures: _Optional[_Iterable[_Union[Departure, _Mapping]]] = ..., realtime: bool = ..., top_ups: _Optional[_Iterable[_Union[QuayDepartures, _Mapping]]] = ...) -> None: ...

class DownstreamStop(_message.Message):
    __slots__ = ["arr", "quay_id", "seq", "station"]
    ARR_FIELD_NUMBER: _ClassVar[int]
    QUAY_ID_FIELD_NUMBER: _ClassVar[int]
    SEQ_FIELD_NUMBER: _ClassVar[int]
    STATION_FIELD_NUMBER: _ClassVar[int]
    arr: int
    quay_id: str
    seq: int
    station: str
    def __init__(self, seq: _Optional[int] = ..., station: _Optional[str] = ..., quay_id: _Optional[str] = ..., arr: _Optional[int] = ...) -> None: ...

class Due(_message.Message):
    __slots__ = ["aimed_arr", "aimed_dep", "approach_bearing", "arr", "cancelled", "delay_s", "dep", "depart_bearing", "eta_s", "extra", "forecast_arr", "forecast_dep", "headsign", "line", "live_info", "next_stop", "number", "pickup", "planned_label", "prev_stop", "profiled", "quay_id", "quay_label", "seq", "serves_to", "service_date", "state", "trip_id", "vias"]
    AIMED_ARR_FIELD_NUMBER: _ClassVar[int]
    AIMED_DEP_FIELD_NUMBER: _ClassVar[int]
    APPROACH_BEARING_FIELD_NUMBER: _ClassVar[int]
    ARR_FIELD_NUMBER: _ClassVar[int]
    CANCELLED_FIELD_NUMBER: _ClassVar[int]
    DELAY_S_FIELD_NUMBER: _ClassVar[int]
    DEPART_BEARING_FIELD_NUMBER: _ClassVar[int]
    DEP_FIELD_NUMBER: _ClassVar[int]
    ETA_S_FIELD_NUMBER: _ClassVar[int]
    EXTRA_FIELD_NUMBER: _ClassVar[int]
    FORECAST_ARR_FIELD_NUMBER: _ClassVar[int]
    FORECAST_DEP_FIELD_NUMBER: _ClassVar[int]
    HEADSIGN_FIELD_NUMBER: _ClassVar[int]
    LINE_FIELD_NUMBER: _ClassVar[int]
    LIVE_INFO_FIELD_NUMBER: _ClassVar[int]
    NEXT_STOP_FIELD_NUMBER: _ClassVar[int]
    NUMBER_FIELD_NUMBER: _ClassVar[int]
    PICKUP_FIELD_NUMBER: _ClassVar[int]
    PLANNED_LABEL_FIELD_NUMBER: _ClassVar[int]
    PREV_STOP_FIELD_NUMBER: _ClassVar[int]
    PROFILED_FIELD_NUMBER: _ClassVar[int]
    QUAY_ID_FIELD_NUMBER: _ClassVar[int]
    QUAY_LABEL_FIELD_NUMBER: _ClassVar[int]
    SEQ_FIELD_NUMBER: _ClassVar[int]
    SERVES_TO_FIELD_NUMBER: _ClassVar[int]
    SERVICE_DATE_FIELD_NUMBER: _ClassVar[int]
    STATE_FIELD_NUMBER: _ClassVar[int]
    TRIP_ID_FIELD_NUMBER: _ClassVar[int]
    VIAS_FIELD_NUMBER: _ClassVar[int]
    aimed_arr: int
    aimed_dep: int
    approach_bearing: float
    arr: int
    cancelled: bool
    delay_s: int
    dep: int
    depart_bearing: float
    eta_s: int
    extra: bool
    forecast_arr: int
    forecast_dep: int
    headsign: str
    line: Line
    live_info: LiveInfo
    next_stop: Coord
    number: str
    pickup: bool
    planned_label: str
    prev_stop: Coord
    profiled: bool
    quay_id: str
    quay_label: str
    seq: int
    serves_to: bool
    service_date: str
    state: DueState
    trip_id: str
    vias: _containers.RepeatedScalarFieldContainer[str]
    def __init__(self, trip_id: _Optional[str] = ..., service_date: _Optional[str] = ..., seq: _Optional[int] = ..., line: _Optional[_Union[Line, _Mapping]] = ..., headsign: _Optional[str] = ..., number: _Optional[str] = ..., vias: _Optional[_Iterable[str]] = ..., quay_id: _Optional[str] = ..., quay_label: _Optional[str] = ..., planned_label: _Optional[str] = ..., arr: _Optional[int] = ..., dep: _Optional[int] = ..., delay_s: _Optional[int] = ..., cancelled: bool = ..., approach_bearing: _Optional[float] = ..., depart_bearing: _Optional[float] = ..., state: _Optional[_Union[DueState, str]] = ..., eta_s: _Optional[int] = ..., live_info: _Optional[_Union[LiveInfo, _Mapping]] = ..., extra: bool = ..., profiled: bool = ..., forecast_arr: _Optional[int] = ..., forecast_dep: _Optional[int] = ..., aimed_arr: _Optional[int] = ..., aimed_dep: _Optional[int] = ..., pickup: bool = ..., serves_to: bool = ..., prev_stop: _Optional[_Union[Coord, _Mapping]] = ..., next_stop: _Optional[_Union[Coord, _Mapping]] = ...) -> None: ...

class DueRequest(_message.Message):
    __slots__ = ["after", "before", "limit", "near", "quay", "radius", "station", "t", "to"]
    AFTER_FIELD_NUMBER: _ClassVar[int]
    BEFORE_FIELD_NUMBER: _ClassVar[int]
    LIMIT_FIELD_NUMBER: _ClassVar[int]
    NEAR_FIELD_NUMBER: _ClassVar[int]
    QUAY_FIELD_NUMBER: _ClassVar[int]
    RADIUS_FIELD_NUMBER: _ClassVar[int]
    STATION_FIELD_NUMBER: _ClassVar[int]
    TO_FIELD_NUMBER: _ClassVar[int]
    T_FIELD_NUMBER: _ClassVar[int]
    after: int
    before: int
    limit: int
    near: Coord
    quay: str
    radius: float
    station: str
    t: int
    to: str
    def __init__(self, quay: _Optional[str] = ..., station: _Optional[str] = ..., near: _Optional[_Union[Coord, _Mapping]] = ..., radius: _Optional[float] = ..., t: _Optional[int] = ..., before: _Optional[int] = ..., after: _Optional[int] = ..., limit: _Optional[int] = ..., to: _Optional[str] = ...) -> None: ...

class DueResponse(_message.Message):
    __slots__ = ["complete", "due", "t", "truncated"]
    COMPLETE_FIELD_NUMBER: _ClassVar[int]
    DUE_FIELD_NUMBER: _ClassVar[int]
    TRUNCATED_FIELD_NUMBER: _ClassVar[int]
    T_FIELD_NUMBER: _ClassVar[int]
    complete: bool
    due: _containers.RepeatedCompositeFieldContainer[Due]
    t: int
    truncated: bool
    def __init__(self, t: _Optional[int] = ..., complete: bool = ..., truncated: bool = ..., due: _Optional[_Iterable[_Union[Due, _Mapping]]] = ...) -> None: ...

class FeedStatus(_message.Message):
    __slots__ = ["error", "journeys", "matched", "name", "polled_at", "updated_at"]
    ERROR_FIELD_NUMBER: _ClassVar[int]
    JOURNEYS_FIELD_NUMBER: _ClassVar[int]
    MATCHED_FIELD_NUMBER: _ClassVar[int]
    NAME_FIELD_NUMBER: _ClassVar[int]
    POLLED_AT_FIELD_NUMBER: _ClassVar[int]
    UPDATED_AT_FIELD_NUMBER: _ClassVar[int]
    error: str
    journeys: int
    matched: int
    name: Feed
    polled_at: int
    updated_at: int
    def __init__(self, name: _Optional[_Union[Feed, str]] = ..., updated_at: _Optional[int] = ..., polled_at: _Optional[int] = ..., journeys: _Optional[int] = ..., matched: _Optional[int] = ..., error: _Optional[str] = ...) -> None: ...

class FlatterWay(_message.Message):
    __slots__ = ["extra_s", "less_climb_m"]
    EXTRA_S_FIELD_NUMBER: _ClassVar[int]
    LESS_CLIMB_M_FIELD_NUMBER: _ClassVar[int]
    extra_s: int
    less_climb_m: int
    def __init__(self, extra_s: _Optional[int] = ..., less_climb_m: _Optional[int] = ...) -> None: ...

class Floor(_message.Message):
    __slots__ = ["level"]
    LEVEL_FIELD_NUMBER: _ClassVar[int]
    level: float
    def __init__(self, level: _Optional[float] = ...) -> None: ...

class Formation(_message.Message):
    __slots__ = ["stops", "vehicles"]
    STOPS_FIELD_NUMBER: _ClassVar[int]
    VEHICLES_FIELD_NUMBER: _ClassVar[int]
    stops: _containers.RepeatedCompositeFieldContainer[FormationStop]
    vehicles: _containers.RepeatedCompositeFieldContainer[FormationVehicle]
    def __init__(self, stops: _Optional[_Iterable[_Union[FormationStop, _Mapping]]] = ..., vehicles: _Optional[_Iterable[_Union[FormationVehicle, _Mapping]]] = ...) -> None: ...

class FormationGoal(_message.Message):
    __slots__ = ["destination", "from_position", "to_position"]
    DESTINATION_FIELD_NUMBER: _ClassVar[int]
    FROM_POSITION_FIELD_NUMBER: _ClassVar[int]
    TO_POSITION_FIELD_NUMBER: _ClassVar[int]
    destination: str
    from_position: int
    to_position: int
    def __init__(self, from_position: _Optional[int] = ..., to_position: _Optional[int] = ..., destination: _Optional[str] = ...) -> None: ...

class FormationRequest(_message.Message):
    __slots__ = ["date", "evu", "train"]
    DATE_FIELD_NUMBER: _ClassVar[int]
    EVU_FIELD_NUMBER: _ClassVar[int]
    TRAIN_FIELD_NUMBER: _ClassVar[int]
    date: str
    evu: str
    train: str
    def __init__(self, evu: _Optional[str] = ..., date: _Optional[str] = ..., train: _Optional[str] = ...) -> None: ...

class FormationStop(_message.Message):
    __slots__ = ["goals", "uic"]
    GOALS_FIELD_NUMBER: _ClassVar[int]
    UIC_FIELD_NUMBER: _ClassVar[int]
    goals: _containers.RepeatedCompositeFieldContainer[FormationGoal]
    uic: str
    def __init__(self, uic: _Optional[str] = ..., goals: _Optional[_Iterable[_Union[FormationGoal, _Mapping]]] = ...) -> None: ...

class FormationVehicle(_message.Message):
    __slots__ = ["beds", "bike", "bike_hooks", "bike_platform", "business", "closed", "evn", "family", "from_uic", "length_m", "low_floor", "number", "position", "restaurant_places", "seats_first", "seats_second", "short_kind", "status", "stops", "stroller", "to_uic", "type_code", "wheelchair", "wheelchair_spaces"]
    BEDS_FIELD_NUMBER: _ClassVar[int]
    BIKE_FIELD_NUMBER: _ClassVar[int]
    BIKE_HOOKS_FIELD_NUMBER: _ClassVar[int]
    BIKE_PLATFORM_FIELD_NUMBER: _ClassVar[int]
    BUSINESS_FIELD_NUMBER: _ClassVar[int]
    CLOSED_FIELD_NUMBER: _ClassVar[int]
    EVN_FIELD_NUMBER: _ClassVar[int]
    FAMILY_FIELD_NUMBER: _ClassVar[int]
    FROM_UIC_FIELD_NUMBER: _ClassVar[int]
    LENGTH_M_FIELD_NUMBER: _ClassVar[int]
    LOW_FLOOR_FIELD_NUMBER: _ClassVar[int]
    NUMBER_FIELD_NUMBER: _ClassVar[int]
    POSITION_FIELD_NUMBER: _ClassVar[int]
    RESTAURANT_PLACES_FIELD_NUMBER: _ClassVar[int]
    SEATS_FIRST_FIELD_NUMBER: _ClassVar[int]
    SEATS_SECOND_FIELD_NUMBER: _ClassVar[int]
    SHORT_KIND_FIELD_NUMBER: _ClassVar[int]
    STATUS_FIELD_NUMBER: _ClassVar[int]
    STOPS_FIELD_NUMBER: _ClassVar[int]
    STROLLER_FIELD_NUMBER: _ClassVar[int]
    TO_UIC_FIELD_NUMBER: _ClassVar[int]
    TYPE_CODE_FIELD_NUMBER: _ClassVar[int]
    WHEELCHAIR_FIELD_NUMBER: _ClassVar[int]
    WHEELCHAIR_SPACES_FIELD_NUMBER: _ClassVar[int]
    beds: int
    bike: bool
    bike_hooks: int
    bike_platform: bool
    business: bool
    closed: bool
    evn: str
    family: bool
    from_uic: str
    length_m: float
    low_floor: bool
    number: int
    position: int
    restaurant_places: int
    seats_first: int
    seats_second: int
    short_kind: str
    status: str
    stops: _containers.RepeatedCompositeFieldContainer[FormationVehicleAt]
    stroller: bool
    to_uic: str
    type_code: str
    wheelchair: bool
    wheelchair_spaces: int
    def __init__(self, position: _Optional[int] = ..., number: _Optional[int] = ..., type_code: _Optional[str] = ..., evn: _Optional[str] = ..., stops: _Optional[_Iterable[_Union[FormationVehicleAt, _Mapping]]] = ..., from_uic: _Optional[str] = ..., to_uic: _Optional[str] = ..., length_m: _Optional[float] = ..., seats_first: _Optional[int] = ..., seats_second: _Optional[int] = ..., restaurant_places: _Optional[int] = ..., beds: _Optional[int] = ..., bike_platform: bool = ..., bike_hooks: _Optional[int] = ..., low_floor: bool = ..., closed: bool = ..., status: _Optional[str] = ..., wheelchair_spaces: _Optional[int] = ..., wheelchair: bool = ..., bike: bool = ..., stroller: bool = ..., family: bool = ..., business: bool = ..., short_kind: _Optional[str] = ...) -> None: ...

class FormationVehicleAt(_message.Message):
    __slots__ = ["sectors", "uic"]
    SECTORS_FIELD_NUMBER: _ClassVar[int]
    UIC_FIELD_NUMBER: _ClassVar[int]
    sectors: str
    uic: str
    def __init__(self, uic: _Optional[str] = ..., sectors: _Optional[str] = ...) -> None: ...

class HeldJourney(_message.Message):
    __slots__ = ["legs", "said"]
    LEGS_FIELD_NUMBER: _ClassVar[int]
    SAID_FIELD_NUMBER: _ClassVar[int]
    legs: _containers.RepeatedCompositeFieldContainer[HeldLeg]
    said: JourneySaid
    def __init__(self, legs: _Optional[_Iterable[_Union[HeldLeg, _Mapping]]] = ..., said: _Optional[_Union[JourneySaid, _Mapping]] = ...) -> None: ...

class HeldLeg(_message.Message):
    __slots__ = ["ride", "walk"]
    RIDE_FIELD_NUMBER: _ClassVar[int]
    WALK_FIELD_NUMBER: _ClassVar[int]
    ride: HeldRide
    walk: HeldWalk
    def __init__(self, ride: _Optional[_Union[HeldRide, _Mapping]] = ..., walk: _Optional[_Union[HeldWalk, _Mapping]] = ...) -> None: ...

class HeldRide(_message.Message):
    __slots__ = ["arr", "cancelled", "dep", "from_seq", "last_arr", "last_at", "last_dep", "onboard", "service_date", "stay_on_board", "to_seq", "trip_id"]
    ARR_FIELD_NUMBER: _ClassVar[int]
    CANCELLED_FIELD_NUMBER: _ClassVar[int]
    DEP_FIELD_NUMBER: _ClassVar[int]
    FROM_SEQ_FIELD_NUMBER: _ClassVar[int]
    LAST_ARR_FIELD_NUMBER: _ClassVar[int]
    LAST_AT_FIELD_NUMBER: _ClassVar[int]
    LAST_DEP_FIELD_NUMBER: _ClassVar[int]
    ONBOARD_FIELD_NUMBER: _ClassVar[int]
    SERVICE_DATE_FIELD_NUMBER: _ClassVar[int]
    STAY_ON_BOARD_FIELD_NUMBER: _ClassVar[int]
    TO_SEQ_FIELD_NUMBER: _ClassVar[int]
    TRIP_ID_FIELD_NUMBER: _ClassVar[int]
    arr: int
    cancelled: bool
    dep: int
    from_seq: int
    last_arr: int
    last_at: int
    last_dep: int
    onboard: bool
    service_date: str
    stay_on_board: bool
    to_seq: int
    trip_id: str
    def __init__(self, trip_id: _Optional[str] = ..., service_date: _Optional[str] = ..., from_seq: _Optional[int] = ..., to_seq: _Optional[int] = ..., dep: _Optional[int] = ..., arr: _Optional[int] = ..., stay_on_board: bool = ..., onboard: bool = ..., last_dep: _Optional[int] = ..., last_arr: _Optional[int] = ..., last_at: _Optional[int] = ..., cancelled: bool = ...) -> None: ...

class HeldWalk(_message.Message):
    __slots__ = ["dep", "distance_m", "door", "duration_s", "kind"]
    DEP_FIELD_NUMBER: _ClassVar[int]
    DISTANCE_M_FIELD_NUMBER: _ClassVar[int]
    DOOR_FIELD_NUMBER: _ClassVar[int]
    DURATION_S_FIELD_NUMBER: _ClassVar[int]
    KIND_FIELD_NUMBER: _ClassVar[int]
    dep: int
    distance_m: int
    door: bool
    duration_s: int
    kind: WalkKind
    def __init__(self, kind: _Optional[_Union[WalkKind, str]] = ..., dep: _Optional[int] = ..., duration_s: _Optional[int] = ..., distance_m: _Optional[int] = ..., door: bool = ...) -> None: ...

class HopWay(_message.Message):
    __slots__ = ["motion", "path", "span", "straight"]
    MOTION_FIELD_NUMBER: _ClassVar[int]
    PATH_FIELD_NUMBER: _ClassVar[int]
    SPAN_FIELD_NUMBER: _ClassVar[int]
    STRAIGHT_FIELD_NUMBER: _ClassVar[int]
    motion: Motion
    path: str
    span: Span
    straight: bool
    def __init__(self, path: _Optional[str] = ..., straight: bool = ..., span: _Optional[_Union[Span, _Mapping]] = ..., motion: _Optional[_Union[Motion, _Mapping]] = ...) -> None: ...

class IdentifyCandidate(_message.Message):
    __slots__ = ["downstream", "evidence", "extra", "headsign", "line", "live_info", "quay_id", "score", "seq", "service_date", "trip_id"]
    DOWNSTREAM_FIELD_NUMBER: _ClassVar[int]
    EVIDENCE_FIELD_NUMBER: _ClassVar[int]
    EXTRA_FIELD_NUMBER: _ClassVar[int]
    HEADSIGN_FIELD_NUMBER: _ClassVar[int]
    LINE_FIELD_NUMBER: _ClassVar[int]
    LIVE_INFO_FIELD_NUMBER: _ClassVar[int]
    QUAY_ID_FIELD_NUMBER: _ClassVar[int]
    SCORE_FIELD_NUMBER: _ClassVar[int]
    SEQ_FIELD_NUMBER: _ClassVar[int]
    SERVICE_DATE_FIELD_NUMBER: _ClassVar[int]
    TRIP_ID_FIELD_NUMBER: _ClassVar[int]
    downstream: _containers.RepeatedCompositeFieldContainer[DownstreamStop]
    evidence: IdentifyEvidence
    extra: bool
    headsign: str
    line: Line
    live_info: LiveInfo
    quay_id: str
    score: float
    seq: int
    service_date: str
    trip_id: str
    def __init__(self, trip_id: _Optional[str] = ..., service_date: _Optional[str] = ..., score: _Optional[float] = ..., line: _Optional[_Union[Line, _Mapping]] = ..., headsign: _Optional[str] = ..., seq: _Optional[int] = ..., quay_id: _Optional[str] = ..., downstream: _Optional[_Iterable[_Union[DownstreamStop, _Mapping]]] = ..., evidence: _Optional[_Union[IdentifyEvidence, _Mapping]] = ..., live_info: _Optional[_Union[LiveInfo, _Mapping]] = ..., extra: bool = ...) -> None: ...

class IdentifyEvidence(_message.Message):
    __slots__ = ["bearing_diff", "distance_m", "line", "text", "time_off_s"]
    BEARING_DIFF_FIELD_NUMBER: _ClassVar[int]
    DISTANCE_M_FIELD_NUMBER: _ClassVar[int]
    LINE_FIELD_NUMBER: _ClassVar[int]
    TEXT_FIELD_NUMBER: _ClassVar[int]
    TIME_OFF_S_FIELD_NUMBER: _ClassVar[int]
    bearing_diff: float
    distance_m: int
    line: LineEvidence
    text: float
    time_off_s: int
    def __init__(self, line: _Optional[_Union[LineEvidence, str]] = ..., text: _Optional[float] = ..., distance_m: _Optional[int] = ..., time_off_s: _Optional[int] = ..., bearing_diff: _Optional[float] = ...) -> None: ...

class IdentifyRequest(_message.Message):
    __slots__ = ["bearing", "headsign", "line", "pos", "quay", "radius", "t"]
    BEARING_FIELD_NUMBER: _ClassVar[int]
    HEADSIGN_FIELD_NUMBER: _ClassVar[int]
    LINE_FIELD_NUMBER: _ClassVar[int]
    POS_FIELD_NUMBER: _ClassVar[int]
    QUAY_FIELD_NUMBER: _ClassVar[int]
    RADIUS_FIELD_NUMBER: _ClassVar[int]
    T_FIELD_NUMBER: _ClassVar[int]
    bearing: float
    headsign: str
    line: str
    pos: Coord
    quay: str
    radius: float
    t: int
    def __init__(self, pos: _Optional[_Union[Coord, _Mapping]] = ..., t: _Optional[int] = ..., line: _Optional[str] = ..., headsign: _Optional[str] = ..., bearing: _Optional[float] = ..., radius: _Optional[float] = ..., quay: _Optional[str] = ...) -> None: ...

class IdentifyResponse(_message.Message):
    __slots__ = ["candidates", "confidence", "result", "t"]
    CANDIDATES_FIELD_NUMBER: _ClassVar[int]
    CONFIDENCE_FIELD_NUMBER: _ClassVar[int]
    RESULT_FIELD_NUMBER: _ClassVar[int]
    T_FIELD_NUMBER: _ClassVar[int]
    candidates: _containers.RepeatedCompositeFieldContainer[IdentifyCandidate]
    confidence: float
    result: IdentifyResult
    t: int
    def __init__(self, t: _Optional[int] = ..., result: _Optional[_Union[IdentifyResult, str]] = ..., confidence: _Optional[float] = ..., candidates: _Optional[_Iterable[_Union[IdentifyCandidate, _Mapping]]] = ...) -> None: ...

class Journey(_message.Message):
    __slots__ = ["alerts", "arr", "dep", "duration_s", "held", "id", "known", "legs", "outside", "said", "transfers", "via", "walk_m", "walk_s"]
    class Heard(_message.Message):
        __slots__ = ["at", "fails", "trip"]
        AT_FIELD_NUMBER: _ClassVar[int]
        FAILS_FIELD_NUMBER: _ClassVar[int]
        TRIP_FIELD_NUMBER: _ClassVar[int]
        at: float
        fails: int
        trip: Trip
        def __init__(self, trip: _Optional[_Union[Trip, _Mapping]] = ..., at: _Optional[float] = ..., fails: _Optional[int] = ...) -> None: ...
    class Known(_message.Message):
        __slots__ = ["heard", "plan", "ways"]
        HEARD_FIELD_NUMBER: _ClassVar[int]
        PLAN_FIELD_NUMBER: _ClassVar[int]
        WAYS_FIELD_NUMBER: _ClassVar[int]
        heard: _containers.RepeatedCompositeFieldContainer[Journey.Heard]
        plan: Journey
        ways: _containers.RepeatedCompositeFieldContainer[Journey.Way]
        def __init__(self, plan: _Optional[_Union[Journey, _Mapping]] = ..., heard: _Optional[_Iterable[_Union[Journey.Heard, _Mapping]]] = ..., ways: _Optional[_Iterable[_Union[Journey.Way, _Mapping]]] = ...) -> None: ...
    class Way(_message.Message):
        __slots__ = ["ends", "notice", "station", "step", "walk", "walked"]
        ENDS_FIELD_NUMBER: _ClassVar[int]
        NOTICE_FIELD_NUMBER: _ClassVar[int]
        STATION_FIELD_NUMBER: _ClassVar[int]
        STEP_FIELD_NUMBER: _ClassVar[int]
        WALKED_FIELD_NUMBER: _ClassVar[int]
        WALK_FIELD_NUMBER: _ClassVar[int]
        ends: str
        notice: str
        station: bool
        step: int
        walk: Walk
        walked: str
        def __init__(self, step: _Optional[int] = ..., ends: _Optional[str] = ..., walk: _Optional[_Union[Walk, _Mapping]] = ..., station: bool = ..., notice: _Optional[str] = ..., walked: _Optional[str] = ...) -> None: ...
    ALERTS_FIELD_NUMBER: _ClassVar[int]
    ARR_FIELD_NUMBER: _ClassVar[int]
    DEP_FIELD_NUMBER: _ClassVar[int]
    DURATION_S_FIELD_NUMBER: _ClassVar[int]
    HELD_FIELD_NUMBER: _ClassVar[int]
    ID_FIELD_NUMBER: _ClassVar[int]
    KNOWN_FIELD_NUMBER: _ClassVar[int]
    LEGS_FIELD_NUMBER: _ClassVar[int]
    OUTSIDE_FIELD_NUMBER: _ClassVar[int]
    SAID_FIELD_NUMBER: _ClassVar[int]
    TRANSFERS_FIELD_NUMBER: _ClassVar[int]
    VIA_FIELD_NUMBER: _ClassVar[int]
    WALK_M_FIELD_NUMBER: _ClassVar[int]
    WALK_S_FIELD_NUMBER: _ClassVar[int]
    alerts: _containers.RepeatedCompositeFieldContainer[JourneyAlert]
    arr: int
    dep: int
    duration_s: int
    held: HeldJourney
    id: str
    known: Journey.Known
    legs: _containers.RepeatedCompositeFieldContainer[Leg]
    outside: Outside
    said: JourneySaid
    transfers: int
    via: _containers.RepeatedCompositeFieldContainer[Via]
    walk_m: int
    walk_s: int
    def __init__(self, id: _Optional[str] = ..., dep: _Optional[int] = ..., arr: _Optional[int] = ..., duration_s: _Optional[int] = ..., transfers: _Optional[int] = ..., walk_s: _Optional[int] = ..., walk_m: _Optional[int] = ..., legs: _Optional[_Iterable[_Union[Leg, _Mapping]]] = ..., alerts: _Optional[_Iterable[_Union[JourneyAlert, _Mapping]]] = ..., outside: _Optional[_Union[Outside, _Mapping]] = ..., said: _Optional[_Union[JourneySaid, _Mapping]] = ..., via: _Optional[_Iterable[_Union[Via, _Mapping]]] = ..., held: _Optional[_Union[HeldJourney, _Mapping]] = ..., known: _Optional[_Union[Journey.Known, _Mapping]] = ...) -> None: ...

class JourneyAlert(_message.Message):
    __slots__ = ["kind", "leg", "severity", "text"]
    KIND_FIELD_NUMBER: _ClassVar[int]
    LEG_FIELD_NUMBER: _ClassVar[int]
    SEVERITY_FIELD_NUMBER: _ClassVar[int]
    TEXT_FIELD_NUMBER: _ClassVar[int]
    kind: AlertKind
    leg: int
    severity: AlertSeverity
    text: str
    def __init__(self, severity: _Optional[_Union[AlertSeverity, str]] = ..., kind: _Optional[_Union[AlertKind, str]] = ..., leg: _Optional[int] = ..., text: _Optional[str] = ...) -> None: ...

class JourneySaid(_message.Message):
    __slots__ = ["arrive", "be_there", "changes", "first", "free_at", "late_min", "leave", "rides", "stay_s"]
    ARRIVE_FIELD_NUMBER: _ClassVar[int]
    BE_THERE_FIELD_NUMBER: _ClassVar[int]
    CHANGES_FIELD_NUMBER: _ClassVar[int]
    FIRST_FIELD_NUMBER: _ClassVar[int]
    FREE_AT_FIELD_NUMBER: _ClassVar[int]
    LATE_MIN_FIELD_NUMBER: _ClassVar[int]
    LEAVE_FIELD_NUMBER: _ClassVar[int]
    RIDES_FIELD_NUMBER: _ClassVar[int]
    STAY_S_FIELD_NUMBER: _ClassVar[int]
    arrive: int
    be_there: int
    changes: _containers.RepeatedCompositeFieldContainer[SaidChange]
    first: SaidChange
    free_at: int
    late_min: int
    leave: int
    rides: _containers.RepeatedCompositeFieldContainer[SaidRide]
    stay_s: int
    def __init__(self, leave: _Optional[int] = ..., be_there: _Optional[int] = ..., arrive: _Optional[int] = ..., free_at: _Optional[int] = ..., late_min: _Optional[int] = ..., rides: _Optional[_Iterable[_Union[SaidRide, _Mapping]]] = ..., changes: _Optional[_Iterable[_Union[SaidChange, _Mapping]]] = ..., first: _Optional[_Union[SaidChange, _Mapping]] = ..., stay_s: _Optional[int] = ...) -> None: ...

class Leg(_message.Message):
    __slots__ = ["ride", "walk"]
    RIDE_FIELD_NUMBER: _ClassVar[int]
    WALK_FIELD_NUMBER: _ClassVar[int]
    ride: RideLeg
    walk: Walk
    def __init__(self, ride: _Optional[_Union[RideLeg, _Mapping]] = ..., walk: _Optional[_Union[Walk, _Mapping]] = ...) -> None: ...

class Line(_message.Message):
    __slots__ = ["category", "mode", "name", "operator"]
    CATEGORY_FIELD_NUMBER: _ClassVar[int]
    MODE_FIELD_NUMBER: _ClassVar[int]
    NAME_FIELD_NUMBER: _ClassVar[int]
    OPERATOR_FIELD_NUMBER: _ClassVar[int]
    category: str
    mode: Mode
    name: str
    operator: str
    def __init__(self, name: _Optional[str] = ..., category: _Optional[str] = ..., mode: _Optional[_Union[Mode, str]] = ..., operator: _Optional[str] = ...) -> None: ...

class LiveInfo(_message.Message):
    __slots__ = ["age_s", "congestion", "inaccurate", "observed_kind", "observed_seq", "source", "state", "updated_at"]
    AGE_S_FIELD_NUMBER: _ClassVar[int]
    CONGESTION_FIELD_NUMBER: _ClassVar[int]
    INACCURATE_FIELD_NUMBER: _ClassVar[int]
    OBSERVED_KIND_FIELD_NUMBER: _ClassVar[int]
    OBSERVED_SEQ_FIELD_NUMBER: _ClassVar[int]
    SOURCE_FIELD_NUMBER: _ClassVar[int]
    STATE_FIELD_NUMBER: _ClassVar[int]
    UPDATED_AT_FIELD_NUMBER: _ClassVar[int]
    age_s: int
    congestion: bool
    inaccurate: bool
    observed_kind: ObservedKind
    observed_seq: int
    source: LiveSource
    state: LiveState
    updated_at: int
    def __init__(self, state: _Optional[_Union[LiveState, str]] = ..., source: _Optional[_Union[LiveSource, str]] = ..., observed_seq: _Optional[int] = ..., observed_kind: _Optional[_Union[ObservedKind, str]] = ..., updated_at: _Optional[int] = ..., age_s: _Optional[int] = ..., inaccurate: bool = ..., congestion: bool = ...) -> None: ...

class MatchNext(_message.Message):
    __slots__ = ["service_date", "to_seq", "trip_id"]
    SERVICE_DATE_FIELD_NUMBER: _ClassVar[int]
    TO_SEQ_FIELD_NUMBER: _ClassVar[int]
    TRIP_ID_FIELD_NUMBER: _ClassVar[int]
    service_date: str
    to_seq: int
    trip_id: str
    def __init__(self, trip_id: _Optional[str] = ..., service_date: _Optional[str] = ..., to_seq: _Optional[int] = ...) -> None: ...

class MatchRef(_message.Message):
    __slots__ = ["from_seq", "service_date", "then", "to_seq", "trip_id"]
    FROM_SEQ_FIELD_NUMBER: _ClassVar[int]
    SERVICE_DATE_FIELD_NUMBER: _ClassVar[int]
    THEN_FIELD_NUMBER: _ClassVar[int]
    TO_SEQ_FIELD_NUMBER: _ClassVar[int]
    TRIP_ID_FIELD_NUMBER: _ClassVar[int]
    from_seq: int
    service_date: str
    then: _containers.RepeatedCompositeFieldContainer[MatchNext]
    to_seq: int
    trip_id: str
    def __init__(self, trip_id: _Optional[str] = ..., service_date: _Optional[str] = ..., from_seq: _Optional[int] = ..., to_seq: _Optional[int] = ..., then: _Optional[_Iterable[_Union[MatchNext, _Mapping]]] = ...) -> None: ...

class MatchRequest(_message.Message):
    __slots__ = ["arr", "dep", "line", "number", "to"]
    ARR_FIELD_NUMBER: _ClassVar[int]
    DEP_FIELD_NUMBER: _ClassVar[int]
    FROM_FIELD_NUMBER: _ClassVar[int]
    LINE_FIELD_NUMBER: _ClassVar[int]
    NUMBER_FIELD_NUMBER: _ClassVar[int]
    TO_FIELD_NUMBER: _ClassVar[int]
    arr: int
    dep: int
    line: str
    number: str
    to: str
    def __init__(self, dep: _Optional[int] = ..., to: _Optional[str] = ..., arr: _Optional[int] = ..., line: _Optional[str] = ..., number: _Optional[str] = ..., **kwargs) -> None: ...

class MatchResponse(_message.Message):
    __slots__ = ["candidates", "match", "reason"]
    CANDIDATES_FIELD_NUMBER: _ClassVar[int]
    MATCH_FIELD_NUMBER: _ClassVar[int]
    REASON_FIELD_NUMBER: _ClassVar[int]
    candidates: int
    match: MatchRef
    reason: MatchReason
    def __init__(self, match: _Optional[_Union[MatchRef, _Mapping]] = ..., candidates: _Optional[int] = ..., reason: _Optional[_Union[MatchReason, str]] = ...) -> None: ...

class Meta(_message.Message):
    __slots__ = ["attribution", "commit", "counts", "features", "feed_version", "realtime", "release", "valid_from", "valid_to", "walk_bbox"]
    ATTRIBUTION_FIELD_NUMBER: _ClassVar[int]
    COMMIT_FIELD_NUMBER: _ClassVar[int]
    COUNTS_FIELD_NUMBER: _ClassVar[int]
    FEATURES_FIELD_NUMBER: _ClassVar[int]
    FEED_VERSION_FIELD_NUMBER: _ClassVar[int]
    REALTIME_FIELD_NUMBER: _ClassVar[int]
    RELEASE_FIELD_NUMBER: _ClassVar[int]
    VALID_FROM_FIELD_NUMBER: _ClassVar[int]
    VALID_TO_FIELD_NUMBER: _ClassVar[int]
    WALK_BBOX_FIELD_NUMBER: _ClassVar[int]
    attribution: _containers.RepeatedScalarFieldContainer[str]
    commit: str
    counts: Counts
    features: _containers.RepeatedScalarFieldContainer[str]
    feed_version: str
    realtime: RealtimeMeta
    release: str
    valid_from: str
    valid_to: str
    walk_bbox: BBox
    def __init__(self, feed_version: _Optional[str] = ..., valid_from: _Optional[str] = ..., valid_to: _Optional[str] = ..., walk_bbox: _Optional[_Union[BBox, _Mapping]] = ..., realtime: _Optional[_Union[RealtimeMeta, _Mapping]] = ..., features: _Optional[_Iterable[str]] = ..., counts: _Optional[_Union[Counts, _Mapping]] = ..., attribution: _Optional[_Iterable[str]] = ..., commit: _Optional[str] = ..., release: _Optional[str] = ...) -> None: ...

class MetaRequest(_message.Message):
    __slots__ = []
    def __init__(self) -> None: ...

class Motion(_message.Message):
    __slots__ = ["accel", "brake", "cruise", "len_m"]
    ACCEL_FIELD_NUMBER: _ClassVar[int]
    BRAKE_FIELD_NUMBER: _ClassVar[int]
    CRUISE_FIELD_NUMBER: _ClassVar[int]
    LEN_M_FIELD_NUMBER: _ClassVar[int]
    accel: float
    brake: float
    cruise: float
    len_m: float
    def __init__(self, accel: _Optional[float] = ..., brake: _Optional[float] = ..., cruise: _Optional[float] = ..., len_m: _Optional[float] = ...) -> None: ...

class Occupancy(_message.Message):
    __slots__ = ["first", "second"]
    FIRST_FIELD_NUMBER: _ClassVar[int]
    SECOND_FIELD_NUMBER: _ClassVar[int]
    first: OccupancyLevel
    second: OccupancyLevel
    def __init__(self, first: _Optional[_Union[OccupancyLevel, str]] = ..., second: _Optional[_Union[OccupancyLevel, str]] = ...) -> None: ...

class Offer(_message.Message):
    __slots__ = ["arr", "cancelled", "dep", "id", "long_walk", "outside_ms", "rides", "transfers"]
    ARR_FIELD_NUMBER: _ClassVar[int]
    CANCELLED_FIELD_NUMBER: _ClassVar[int]
    DEP_FIELD_NUMBER: _ClassVar[int]
    ID_FIELD_NUMBER: _ClassVar[int]
    LONG_WALK_FIELD_NUMBER: _ClassVar[int]
    OUTSIDE_MS_FIELD_NUMBER: _ClassVar[int]
    RIDES_FIELD_NUMBER: _ClassVar[int]
    TRANSFERS_FIELD_NUMBER: _ClassVar[int]
    arr: int
    cancelled: bool
    dep: int
    id: str
    long_walk: bool
    outside_ms: int
    rides: str
    transfers: int
    def __init__(self, id: _Optional[str] = ..., rides: _Optional[str] = ..., dep: _Optional[int] = ..., arr: _Optional[int] = ..., transfers: _Optional[int] = ..., cancelled: bool = ..., long_walk: bool = ..., outside_ms: _Optional[int] = ...) -> None: ...

class OnboardRef(_message.Message):
    __slots__ = ["next_seq", "service_date", "trip_id"]
    NEXT_SEQ_FIELD_NUMBER: _ClassVar[int]
    SERVICE_DATE_FIELD_NUMBER: _ClassVar[int]
    TRIP_ID_FIELD_NUMBER: _ClassVar[int]
    next_seq: int
    service_date: str
    trip_id: str
    def __init__(self, trip_id: _Optional[str] = ..., service_date: _Optional[str] = ..., next_seq: _Optional[int] = ...) -> None: ...

class Onward(_message.Message):
    __slots__ = ["arr", "dep", "forecast_dep", "next_seq", "to", "way"]
    ARR_FIELD_NUMBER: _ClassVar[int]
    DEP_FIELD_NUMBER: _ClassVar[int]
    FORECAST_DEP_FIELD_NUMBER: _ClassVar[int]
    NEXT_SEQ_FIELD_NUMBER: _ClassVar[int]
    TO_FIELD_NUMBER: _ClassVar[int]
    WAY_FIELD_NUMBER: _ClassVar[int]
    arr: int
    dep: int
    forecast_dep: int
    next_seq: int
    to: Coord
    way: HopWay
    def __init__(self, next_seq: _Optional[int] = ..., to: _Optional[_Union[Coord, _Mapping]] = ..., dep: _Optional[int] = ..., arr: _Optional[int] = ..., way: _Optional[_Union[HopWay, _Mapping]] = ..., forecast_dep: _Optional[int] = ...) -> None: ...

class OtherRide(_message.Message):
    __slots__ = ["alight", "board", "headsign", "line", "service_date", "trip_id"]
    ALIGHT_FIELD_NUMBER: _ClassVar[int]
    BOARD_FIELD_NUMBER: _ClassVar[int]
    HEADSIGN_FIELD_NUMBER: _ClassVar[int]
    LINE_FIELD_NUMBER: _ClassVar[int]
    SERVICE_DATE_FIELD_NUMBER: _ClassVar[int]
    TRIP_ID_FIELD_NUMBER: _ClassVar[int]
    alight: StopCall
    board: StopCall
    headsign: str
    line: Line
    service_date: str
    trip_id: str
    def __init__(self, line: _Optional[_Union[Line, _Mapping]] = ..., headsign: _Optional[str] = ..., trip_id: _Optional[str] = ..., service_date: _Optional[str] = ..., board: _Optional[_Union[StopCall, _Mapping]] = ..., alight: _Optional[_Union[StopCall, _Mapping]] = ...) -> None: ...

class OtherStay(_message.Message):
    __slots__ = ["alight", "headsign", "line", "service_date", "trip_id"]
    ALIGHT_FIELD_NUMBER: _ClassVar[int]
    HEADSIGN_FIELD_NUMBER: _ClassVar[int]
    LINE_FIELD_NUMBER: _ClassVar[int]
    SERVICE_DATE_FIELD_NUMBER: _ClassVar[int]
    TRIP_ID_FIELD_NUMBER: _ClassVar[int]
    alight: StopCall
    headsign: str
    line: Line
    service_date: str
    trip_id: str
    def __init__(self, alight: _Optional[_Union[StopCall, _Mapping]] = ..., line: _Optional[_Union[Line, _Mapping]] = ..., headsign: _Optional[str] = ..., trip_id: _Optional[str] = ..., service_date: _Optional[str] = ...) -> None: ...

class OtherWalk(_message.Message):
    __slots__ = []
    def __init__(self) -> None: ...

class OtherWay(_message.Message):
    __slots__ = ["arr", "dep", "ride", "stay", "walk", "walk_s"]
    ARR_FIELD_NUMBER: _ClassVar[int]
    DEP_FIELD_NUMBER: _ClassVar[int]
    RIDE_FIELD_NUMBER: _ClassVar[int]
    STAY_FIELD_NUMBER: _ClassVar[int]
    WALK_FIELD_NUMBER: _ClassVar[int]
    WALK_S_FIELD_NUMBER: _ClassVar[int]
    arr: int
    dep: int
    ride: OtherRide
    stay: OtherStay
    walk: OtherWalk
    walk_s: int
    def __init__(self, ride: _Optional[_Union[OtherRide, _Mapping]] = ..., stay: _Optional[_Union[OtherStay, _Mapping]] = ..., walk: _Optional[_Union[OtherWalk, _Mapping]] = ..., walk_s: _Optional[int] = ..., dep: _Optional[int] = ..., arr: _Optional[int] = ...) -> None: ...

class Outside(_message.Message):
    __slots__ = ["secs", "waits"]
    SECS_FIELD_NUMBER: _ClassVar[int]
    WAITS_FIELD_NUMBER: _ClassVar[int]
    secs: float
    waits: _containers.RepeatedCompositeFieldContainer[OutsideWait]
    def __init__(self, secs: _Optional[float] = ..., waits: _Optional[_Iterable[_Union[OutsideWait, _Mapping]]] = ...) -> None: ...

class OutsideWait(_message.Message):
    __slots__ = ["cover", "refuge", "refuge_s", "ride", "secs"]
    COVER_FIELD_NUMBER: _ClassVar[int]
    REFUGE_FIELD_NUMBER: _ClassVar[int]
    REFUGE_S_FIELD_NUMBER: _ClassVar[int]
    RIDE_FIELD_NUMBER: _ClassVar[int]
    SECS_FIELD_NUMBER: _ClassVar[int]
    cover: StopCover
    refuge: bool
    refuge_s: int
    ride: int
    secs: int
    def __init__(self, ride: _Optional[int] = ..., secs: _Optional[int] = ..., cover: _Optional[_Union[StopCover, str]] = ..., refuge_s: _Optional[int] = ..., refuge: bool = ...) -> None: ...

class Place(_message.Message):
    __slots__ = ["category", "detail", "dist_m", "icon", "id", "info", "kind", "modes", "name", "pos", "prominence", "tag"]
    CATEGORY_FIELD_NUMBER: _ClassVar[int]
    DETAIL_FIELD_NUMBER: _ClassVar[int]
    DIST_M_FIELD_NUMBER: _ClassVar[int]
    ICON_FIELD_NUMBER: _ClassVar[int]
    ID_FIELD_NUMBER: _ClassVar[int]
    INFO_FIELD_NUMBER: _ClassVar[int]
    KIND_FIELD_NUMBER: _ClassVar[int]
    MODES_FIELD_NUMBER: _ClassVar[int]
    NAME_FIELD_NUMBER: _ClassVar[int]
    POS_FIELD_NUMBER: _ClassVar[int]
    PROMINENCE_FIELD_NUMBER: _ClassVar[int]
    TAG_FIELD_NUMBER: _ClassVar[int]
    category: str
    detail: str
    dist_m: int
    icon: str
    id: str
    info: PoiInfo
    kind: PlaceKind
    modes: _containers.RepeatedScalarFieldContainer[Mode]
    name: str
    pos: Coord
    prominence: int
    tag: str
    def __init__(self, id: _Optional[str] = ..., kind: _Optional[_Union[PlaceKind, str]] = ..., name: _Optional[str] = ..., detail: _Optional[str] = ..., pos: _Optional[_Union[Coord, _Mapping]] = ..., modes: _Optional[_Iterable[_Union[Mode, str]]] = ..., dist_m: _Optional[int] = ..., icon: _Optional[str] = ..., category: _Optional[str] = ..., info: _Optional[_Union[PoiInfo, _Mapping]] = ..., prominence: _Optional[int] = ..., tag: _Optional[str] = ...) -> None: ...

class PlaceRef(_message.Message):
    __slots__ = ["exact", "heading", "id", "name", "pos", "quay"]
    EXACT_FIELD_NUMBER: _ClassVar[int]
    HEADING_FIELD_NUMBER: _ClassVar[int]
    ID_FIELD_NUMBER: _ClassVar[int]
    NAME_FIELD_NUMBER: _ClassVar[int]
    POS_FIELD_NUMBER: _ClassVar[int]
    QUAY_FIELD_NUMBER: _ClassVar[int]
    exact: bool
    heading: float
    id: str
    name: str
    pos: Coord
    quay: str
    def __init__(self, id: _Optional[str] = ..., pos: _Optional[_Union[Coord, _Mapping]] = ..., name: _Optional[str] = ..., quay: _Optional[str] = ..., exact: bool = ..., heading: _Optional[float] = ...) -> None: ...

class PlanOptions(_message.Message):
    __slots__ = ["escalators", "flatter_changes", "hills", "max_transfers", "max_walk_min", "modes", "stairs", "transfer_margin_s", "walk_speed", "wheelchair"]
    ESCALATORS_FIELD_NUMBER: _ClassVar[int]
    FLATTER_CHANGES_FIELD_NUMBER: _ClassVar[int]
    HILLS_FIELD_NUMBER: _ClassVar[int]
    MAX_TRANSFERS_FIELD_NUMBER: _ClassVar[int]
    MAX_WALK_MIN_FIELD_NUMBER: _ClassVar[int]
    MODES_FIELD_NUMBER: _ClassVar[int]
    STAIRS_FIELD_NUMBER: _ClassVar[int]
    TRANSFER_MARGIN_S_FIELD_NUMBER: _ClassVar[int]
    WALK_SPEED_FIELD_NUMBER: _ClassVar[int]
    WHEELCHAIR_FIELD_NUMBER: _ClassVar[int]
    escalators: bool
    flatter_changes: bool
    hills: Hills
    max_transfers: int
    max_walk_min: float
    modes: _containers.RepeatedScalarFieldContainer[Mode]
    stairs: Stairs
    transfer_margin_s: int
    walk_speed: float
    wheelchair: bool
    def __init__(self, walk_speed: _Optional[float] = ..., stairs: _Optional[_Union[Stairs, str]] = ..., escalators: bool = ..., wheelchair: bool = ..., hills: _Optional[_Union[Hills, str]] = ..., flatter_changes: bool = ..., transfer_margin_s: _Optional[int] = ..., max_walk_min: _Optional[float] = ..., modes: _Optional[_Iterable[_Union[Mode, str]]] = ..., max_transfers: _Optional[int] = ...) -> None: ...

class PlanRequest(_message.Message):
    __slots__ = ["arrive_by", "choose", "onboard", "options", "page", "time", "to", "via"]
    ARRIVE_BY_FIELD_NUMBER: _ClassVar[int]
    CHOOSE_FIELD_NUMBER: _ClassVar[int]
    FROM_FIELD_NUMBER: _ClassVar[int]
    ONBOARD_FIELD_NUMBER: _ClassVar[int]
    OPTIONS_FIELD_NUMBER: _ClassVar[int]
    PAGE_FIELD_NUMBER: _ClassVar[int]
    TIME_FIELD_NUMBER: _ClassVar[int]
    TO_FIELD_NUMBER: _ClassVar[int]
    VIA_FIELD_NUMBER: _ClassVar[int]
    arrive_by: bool
    choose: Choose
    onboard: OnboardRef
    options: PlanOptions
    page: str
    time: int
    to: PlaceRef
    via: _containers.RepeatedCompositeFieldContainer[Via]
    def __init__(self, onboard: _Optional[_Union[OnboardRef, _Mapping]] = ..., to: _Optional[_Union[PlaceRef, _Mapping]] = ..., time: _Optional[int] = ..., arrive_by: bool = ..., options: _Optional[_Union[PlanOptions, _Mapping]] = ..., page: _Optional[str] = ..., via: _Optional[_Iterable[_Union[Via, _Mapping]]] = ..., choose: _Optional[_Union[Choose, _Mapping]] = ..., **kwargs) -> None: ...

class PlanResponse(_message.Message):
    __slots__ = ["choice", "earlier", "journeys", "later", "onward", "realtime", "to", "took_ms", "walk_only"]
    CHOICE_FIELD_NUMBER: _ClassVar[int]
    EARLIER_FIELD_NUMBER: _ClassVar[int]
    FROM_FIELD_NUMBER: _ClassVar[int]
    JOURNEYS_FIELD_NUMBER: _ClassVar[int]
    LATER_FIELD_NUMBER: _ClassVar[int]
    ONWARD_FIELD_NUMBER: _ClassVar[int]
    REALTIME_FIELD_NUMBER: _ClassVar[int]
    TOOK_MS_FIELD_NUMBER: _ClassVar[int]
    TO_FIELD_NUMBER: _ClassVar[int]
    WALK_ONLY_FIELD_NUMBER: _ClassVar[int]
    choice: Choice
    earlier: str
    journeys: _containers.RepeatedCompositeFieldContainer[Journey]
    later: str
    onward: str
    realtime: bool
    to: Place
    took_ms: float
    walk_only: Journey
    def __init__(self, to: _Optional[_Union[Place, _Mapping]] = ..., journeys: _Optional[_Iterable[_Union[Journey, _Mapping]]] = ..., walk_only: _Optional[_Union[Journey, _Mapping]] = ..., earlier: _Optional[str] = ..., later: _Optional[str] = ..., took_ms: _Optional[float] = ..., realtime: bool = ..., choice: _Optional[_Union[Choice, _Mapping]] = ..., onward: _Optional[str] = ..., **kwargs) -> None: ...

class PoiInfo(_message.Message):
    __slots__ = ["brand_wikidata", "cuisine", "diet", "image", "logo", "opening_hours", "phone", "stars", "website", "wheelchair", "wikidata"]
    BRAND_WIKIDATA_FIELD_NUMBER: _ClassVar[int]
    CUISINE_FIELD_NUMBER: _ClassVar[int]
    DIET_FIELD_NUMBER: _ClassVar[int]
    IMAGE_FIELD_NUMBER: _ClassVar[int]
    LOGO_FIELD_NUMBER: _ClassVar[int]
    OPENING_HOURS_FIELD_NUMBER: _ClassVar[int]
    PHONE_FIELD_NUMBER: _ClassVar[int]
    STARS_FIELD_NUMBER: _ClassVar[int]
    WEBSITE_FIELD_NUMBER: _ClassVar[int]
    WHEELCHAIR_FIELD_NUMBER: _ClassVar[int]
    WIKIDATA_FIELD_NUMBER: _ClassVar[int]
    brand_wikidata: str
    cuisine: str
    diet: str
    image: str
    logo: str
    opening_hours: str
    phone: str
    stars: str
    website: str
    wheelchair: str
    wikidata: str
    def __init__(self, cuisine: _Optional[str] = ..., diet: _Optional[str] = ..., opening_hours: _Optional[str] = ..., website: _Optional[str] = ..., phone: _Optional[str] = ..., image: _Optional[str] = ..., wikidata: _Optional[str] = ..., brand_wikidata: _Optional[str] = ..., stars: _Optional[str] = ..., wheelchair: _Optional[str] = ..., logo: _Optional[str] = ...) -> None: ...

class Position(_message.Message):
    __slots__ = ["arr", "basis", "dep", "frac", "heading", "next_seq", "point", "seq", "state", "t", "to", "way"]
    ARR_FIELD_NUMBER: _ClassVar[int]
    BASIS_FIELD_NUMBER: _ClassVar[int]
    DEP_FIELD_NUMBER: _ClassVar[int]
    FRAC_FIELD_NUMBER: _ClassVar[int]
    FROM_FIELD_NUMBER: _ClassVar[int]
    HEADING_FIELD_NUMBER: _ClassVar[int]
    NEXT_SEQ_FIELD_NUMBER: _ClassVar[int]
    POINT_FIELD_NUMBER: _ClassVar[int]
    SEQ_FIELD_NUMBER: _ClassVar[int]
    STATE_FIELD_NUMBER: _ClassVar[int]
    TO_FIELD_NUMBER: _ClassVar[int]
    T_FIELD_NUMBER: _ClassVar[int]
    WAY_FIELD_NUMBER: _ClassVar[int]
    arr: int
    basis: Basis
    dep: int
    frac: float
    heading: float
    next_seq: int
    point: Coord
    seq: int
    state: PositionState
    t: int
    to: Coord
    way: HopWay
    def __init__(self, state: _Optional[_Union[PositionState, str]] = ..., seq: _Optional[int] = ..., to: _Optional[_Union[Coord, _Mapping]] = ..., frac: _Optional[float] = ..., basis: _Optional[_Union[Basis, str]] = ..., t: _Optional[int] = ..., next_seq: _Optional[int] = ..., dep: _Optional[int] = ..., arr: _Optional[int] = ..., way: _Optional[_Union[HopWay, _Mapping]] = ..., point: _Optional[_Union[Coord, _Mapping]] = ..., heading: _Optional[float] = ..., **kwargs) -> None: ...

class PositionFix(_message.Message):
    __slots__ = ["accuracy_m", "age_ms", "course", "pos", "speed"]
    ACCURACY_M_FIELD_NUMBER: _ClassVar[int]
    AGE_MS_FIELD_NUMBER: _ClassVar[int]
    COURSE_FIELD_NUMBER: _ClassVar[int]
    POS_FIELD_NUMBER: _ClassVar[int]
    SPEED_FIELD_NUMBER: _ClassVar[int]
    accuracy_m: int
    age_ms: int
    course: float
    pos: Coord
    speed: float
    def __init__(self, pos: _Optional[_Union[Coord, _Mapping]] = ..., age_ms: _Optional[int] = ..., accuracy_m: _Optional[int] = ..., speed: _Optional[float] = ..., course: _Optional[float] = ...) -> None: ...

class Quay(_message.Message):
    __slots__ = ["access", "id", "label", "level", "modes", "noun", "pos", "precision", "sectors", "side", "sloid", "station_id", "station_name"]
    ACCESS_FIELD_NUMBER: _ClassVar[int]
    ID_FIELD_NUMBER: _ClassVar[int]
    LABEL_FIELD_NUMBER: _ClassVar[int]
    LEVEL_FIELD_NUMBER: _ClassVar[int]
    MODES_FIELD_NUMBER: _ClassVar[int]
    NOUN_FIELD_NUMBER: _ClassVar[int]
    POS_FIELD_NUMBER: _ClassVar[int]
    PRECISION_FIELD_NUMBER: _ClassVar[int]
    SECTORS_FIELD_NUMBER: _ClassVar[int]
    SIDE_FIELD_NUMBER: _ClassVar[int]
    SLOID_FIELD_NUMBER: _ClassVar[int]
    STATION_ID_FIELD_NUMBER: _ClassVar[int]
    STATION_NAME_FIELD_NUMBER: _ClassVar[int]
    access: QuayAccess
    id: str
    label: str
    level: float
    modes: _containers.RepeatedScalarFieldContainer[Mode]
    noun: QuayNoun
    pos: Coord
    precision: QuayPrecision
    sectors: str
    side: QuaySide
    sloid: str
    station_id: str
    station_name: str
    def __init__(self, id: _Optional[str] = ..., sloid: _Optional[str] = ..., station_id: _Optional[str] = ..., station_name: _Optional[str] = ..., label: _Optional[str] = ..., sectors: _Optional[str] = ..., noun: _Optional[_Union[QuayNoun, str]] = ..., pos: _Optional[_Union[Coord, _Mapping]] = ..., precision: _Optional[_Union[QuayPrecision, str]] = ..., level: _Optional[float] = ..., side: _Optional[_Union[QuaySide, _Mapping]] = ..., access: _Optional[_Union[QuayAccess, str]] = ..., modes: _Optional[_Iterable[_Union[Mode, str]]] = ...) -> None: ...

class QuayDepartures(_message.Message):
    __slots__ = ["departures", "quay_id"]
    DEPARTURES_FIELD_NUMBER: _ClassVar[int]
    QUAY_ID_FIELD_NUMBER: _ClassVar[int]
    departures: _containers.RepeatedCompositeFieldContainer[Departure]
    quay_id: str
    def __init__(self, quay_id: _Optional[str] = ..., departures: _Optional[_Iterable[_Union[Departure, _Mapping]]] = ...) -> None: ...

class QuaySide(_message.Message):
    __slots__ = ["of", "side", "street", "text"]
    OF_FIELD_NUMBER: _ClassVar[int]
    SIDE_FIELD_NUMBER: _ClassVar[int]
    STREET_FIELD_NUMBER: _ClassVar[int]
    TEXT_FIELD_NUMBER: _ClassVar[int]
    of: SideOf
    side: Compass
    street: str
    text: str
    def __init__(self, street: _Optional[str] = ..., side: _Optional[_Union[Compass, str]] = ..., of: _Optional[_Union[SideOf, str]] = ..., text: _Optional[str] = ...) -> None: ...

class Range(_message.Message):
    __slots__ = ["to"]
    FROM_FIELD_NUMBER: _ClassVar[int]
    TO_FIELD_NUMBER: _ClassVar[int]
    to: int
    def __init__(self, to: _Optional[int] = ..., **kwargs) -> None: ...

class ReachRequest(_message.Message):
    __slots__ = ["options"]
    FROM_FIELD_NUMBER: _ClassVar[int]
    OPTIONS_FIELD_NUMBER: _ClassVar[int]
    options: PlanOptions
    def __init__(self, options: _Optional[_Union[PlanOptions, _Mapping]] = ..., **kwargs) -> None: ...

class ReachResponse(_message.Message):
    __slots__ = ["stops"]
    STOPS_FIELD_NUMBER: _ClassVar[int]
    stops: _containers.RepeatedCompositeFieldContainer[ReachStop]
    def __init__(self, stops: _Optional[_Iterable[_Union[ReachStop, _Mapping]]] = ...) -> None: ...

class ReachStop(_message.Message):
    __slots__ = ["quay_id", "secs", "via"]
    QUAY_ID_FIELD_NUMBER: _ClassVar[int]
    SECS_FIELD_NUMBER: _ClassVar[int]
    VIA_FIELD_NUMBER: _ClassVar[int]
    quay_id: str
    secs: int
    via: ReachVia
    def __init__(self, quay_id: _Optional[str] = ..., secs: _Optional[int] = ..., via: _Optional[_Union[ReachVia, str]] = ...) -> None: ...

class RealtimeMeta(_message.Message):
    __slots__ = ["enabled", "error", "extras", "feeds", "source", "trips", "updated_at"]
    ENABLED_FIELD_NUMBER: _ClassVar[int]
    ERROR_FIELD_NUMBER: _ClassVar[int]
    EXTRAS_FIELD_NUMBER: _ClassVar[int]
    FEEDS_FIELD_NUMBER: _ClassVar[int]
    SOURCE_FIELD_NUMBER: _ClassVar[int]
    TRIPS_FIELD_NUMBER: _ClassVar[int]
    UPDATED_AT_FIELD_NUMBER: _ClassVar[int]
    enabled: bool
    error: str
    extras: int
    feeds: _containers.RepeatedCompositeFieldContainer[FeedStatus]
    source: LiveSource
    trips: int
    updated_at: int
    def __init__(self, enabled: bool = ..., source: _Optional[_Union[LiveSource, str]] = ..., updated_at: _Optional[int] = ..., trips: _Optional[int] = ..., extras: _Optional[int] = ..., error: _Optional[str] = ..., feeds: _Optional[_Iterable[_Union[FeedStatus, _Mapping]]] = ...) -> None: ...

class RefreshRequest(_message.Message):
    __slots__ = ["journeys", "t"]
    JOURNEYS_FIELD_NUMBER: _ClassVar[int]
    T_FIELD_NUMBER: _ClassVar[int]
    journeys: _containers.RepeatedCompositeFieldContainer[HeldJourney]
    t: int
    def __init__(self, journeys: _Optional[_Iterable[_Union[HeldJourney, _Mapping]]] = ..., t: _Optional[int] = ...) -> None: ...

class RefreshResponse(_message.Message):
    __slots__ = ["realtime", "said", "trips"]
    REALTIME_FIELD_NUMBER: _ClassVar[int]
    SAID_FIELD_NUMBER: _ClassVar[int]
    TRIPS_FIELD_NUMBER: _ClassVar[int]
    realtime: bool
    said: _containers.RepeatedCompositeFieldContainer[JourneySaid]
    trips: _containers.RepeatedCompositeFieldContainer[Trip]
    def __init__(self, trips: _Optional[_Iterable[_Union[Trip, _Mapping]]] = ..., said: _Optional[_Iterable[_Union[JourneySaid, _Mapping]]] = ..., realtime: bool = ...) -> None: ...

class ReverseRequest(_message.Message):
    __slots__ = ["pos", "station"]
    POS_FIELD_NUMBER: _ClassVar[int]
    STATION_FIELD_NUMBER: _ClassVar[int]
    pos: Coord
    station: str
    def __init__(self, pos: _Optional[_Union[Coord, _Mapping]] = ..., station: _Optional[str] = ...) -> None: ...

class RideLeg(_message.Message):
    __slots__ = ["bearing", "bikes", "cancelled", "change_stops", "geometry", "headsign", "headway_s", "intermediate", "line", "live", "number", "onboard", "other_ways", "path", "path_at", "service_date", "stay_on_board", "straight_hops", "to", "towards", "trip_id"]
    BEARING_FIELD_NUMBER: _ClassVar[int]
    BIKES_FIELD_NUMBER: _ClassVar[int]
    CANCELLED_FIELD_NUMBER: _ClassVar[int]
    CHANGE_STOPS_FIELD_NUMBER: _ClassVar[int]
    FROM_FIELD_NUMBER: _ClassVar[int]
    GEOMETRY_FIELD_NUMBER: _ClassVar[int]
    HEADSIGN_FIELD_NUMBER: _ClassVar[int]
    HEADWAY_S_FIELD_NUMBER: _ClassVar[int]
    INTERMEDIATE_FIELD_NUMBER: _ClassVar[int]
    LINE_FIELD_NUMBER: _ClassVar[int]
    LIVE_FIELD_NUMBER: _ClassVar[int]
    NUMBER_FIELD_NUMBER: _ClassVar[int]
    ONBOARD_FIELD_NUMBER: _ClassVar[int]
    OTHER_WAYS_FIELD_NUMBER: _ClassVar[int]
    PATH_AT_FIELD_NUMBER: _ClassVar[int]
    PATH_FIELD_NUMBER: _ClassVar[int]
    SERVICE_DATE_FIELD_NUMBER: _ClassVar[int]
    STAY_ON_BOARD_FIELD_NUMBER: _ClassVar[int]
    STRAIGHT_HOPS_FIELD_NUMBER: _ClassVar[int]
    TOWARDS_FIELD_NUMBER: _ClassVar[int]
    TO_FIELD_NUMBER: _ClassVar[int]
    TRIP_ID_FIELD_NUMBER: _ClassVar[int]
    bearing: float
    bikes: Bikes
    cancelled: bool
    change_stops: _containers.RepeatedCompositeFieldContainer[ChangeStop]
    geometry: str
    headsign: str
    headway_s: int
    intermediate: _containers.RepeatedCompositeFieldContainer[StopCall]
    line: Line
    live: LiveState
    number: str
    onboard: bool
    other_ways: _containers.RepeatedCompositeFieldContainer[OtherWay]
    path: str
    path_at: _containers.RepeatedScalarFieldContainer[int]
    service_date: str
    stay_on_board: bool
    straight_hops: _containers.RepeatedScalarFieldContainer[int]
    to: StopCall
    towards: str
    trip_id: str
    def __init__(self, line: _Optional[_Union[Line, _Mapping]] = ..., headsign: _Optional[str] = ..., number: _Optional[str] = ..., trip_id: _Optional[str] = ..., service_date: _Optional[str] = ..., to: _Optional[_Union[StopCall, _Mapping]] = ..., intermediate: _Optional[_Iterable[_Union[StopCall, _Mapping]]] = ..., geometry: _Optional[str] = ..., path: _Optional[str] = ..., path_at: _Optional[_Iterable[int]] = ..., straight_hops: _Optional[_Iterable[int]] = ..., stay_on_board: bool = ..., onboard: bool = ..., headway_s: _Optional[int] = ..., cancelled: bool = ..., live: _Optional[_Union[LiveState, str]] = ..., towards: _Optional[str] = ..., bearing: _Optional[float] = ..., other_ways: _Optional[_Iterable[_Union[OtherWay, _Mapping]]] = ..., change_stops: _Optional[_Iterable[_Union[ChangeStop, _Mapping]]] = ..., bikes: _Optional[_Union[Bikes, str]] = ..., **kwargs) -> None: ...

class SaidChange(_message.Message):
    __slots__ = ["level", "missed_over_s", "spare_s", "station_walk", "stay_s", "tight_over_s"]
    LEVEL_FIELD_NUMBER: _ClassVar[int]
    MISSED_OVER_S_FIELD_NUMBER: _ClassVar[int]
    SPARE_S_FIELD_NUMBER: _ClassVar[int]
    STATION_WALK_FIELD_NUMBER: _ClassVar[int]
    STAY_S_FIELD_NUMBER: _ClassVar[int]
    TIGHT_OVER_S_FIELD_NUMBER: _ClassVar[int]
    level: ChangeLevel
    missed_over_s: int
    spare_s: int
    station_walk: StationWalk
    stay_s: int
    tight_over_s: int
    def __init__(self, level: _Optional[_Union[ChangeLevel, str]] = ..., spare_s: _Optional[int] = ..., tight_over_s: _Optional[int] = ..., missed_over_s: _Optional[int] = ..., stay_s: _Optional[int] = ..., station_walk: _Optional[_Union[StationWalk, _Mapping]] = ...) -> None: ...

class SaidRide(_message.Message):
    __slots__ = ["alight", "board", "cancelled", "first_leg", "last_leg"]
    ALIGHT_FIELD_NUMBER: _ClassVar[int]
    BOARD_FIELD_NUMBER: _ClassVar[int]
    CANCELLED_FIELD_NUMBER: _ClassVar[int]
    FIRST_LEG_FIELD_NUMBER: _ClassVar[int]
    LAST_LEG_FIELD_NUMBER: _ClassVar[int]
    alight: SaidStop
    board: SaidStop
    cancelled: bool
    first_leg: int
    last_leg: int
    def __init__(self, first_leg: _Optional[int] = ..., last_leg: _Optional[int] = ..., cancelled: bool = ..., board: _Optional[_Union[SaidStop, _Mapping]] = ..., alight: _Optional[_Union[SaidStop, _Mapping]] = ...) -> None: ...

class SaidStop(_message.Message):
    __slots__ = ["late_min", "left_out", "moved_from"]
    LATE_MIN_FIELD_NUMBER: _ClassVar[int]
    LEFT_OUT_FIELD_NUMBER: _ClassVar[int]
    MOVED_FROM_FIELD_NUMBER: _ClassVar[int]
    late_min: int
    left_out: bool
    moved_from: str
    def __init__(self, left_out: bool = ..., late_min: _Optional[int] = ..., moved_from: _Optional[str] = ...) -> None: ...

class SearchRequest(_message.Message):
    __slots__ = ["limit", "named", "near", "q", "radius_m", "tags", "within"]
    LIMIT_FIELD_NUMBER: _ClassVar[int]
    NAMED_FIELD_NUMBER: _ClassVar[int]
    NEAR_FIELD_NUMBER: _ClassVar[int]
    Q_FIELD_NUMBER: _ClassVar[int]
    RADIUS_M_FIELD_NUMBER: _ClassVar[int]
    TAGS_FIELD_NUMBER: _ClassVar[int]
    WITHIN_FIELD_NUMBER: _ClassVar[int]
    limit: int
    named: int
    near: Coord
    q: str
    radius_m: int
    tags: _containers.RepeatedScalarFieldContainer[str]
    within: BBox
    def __init__(self, q: _Optional[str] = ..., near: _Optional[_Union[Coord, _Mapping]] = ..., limit: _Optional[int] = ..., tags: _Optional[_Iterable[str]] = ..., within: _Optional[_Union[BBox, _Mapping]] = ..., radius_m: _Optional[int] = ..., named: _Optional[int] = ...) -> None: ...

class SearchResponse(_message.Message):
    __slots__ = ["results"]
    RESULTS_FIELD_NUMBER: _ClassVar[int]
    results: _containers.RepeatedCompositeFieldContainer[Place]
    def __init__(self, results: _Optional[_Iterable[_Union[Place, _Mapping]]] = ...) -> None: ...

class Span(_message.Message):
    __slots__ = ["end", "start"]
    END_FIELD_NUMBER: _ClassVar[int]
    START_FIELD_NUMBER: _ClassVar[int]
    end: float
    start: float
    def __init__(self, start: _Optional[float] = ..., end: _Optional[float] = ...) -> None: ...

class StationWalk(_message.Message):
    __slots__ = ["alight", "board", "duration_s", "spare_s", "station_id"]
    class End(_message.Message):
        __slots__ = ["label", "level_x2", "pos", "quay_id", "sectors", "seq", "service_date", "sloid", "trip_id"]
        LABEL_FIELD_NUMBER: _ClassVar[int]
        LEVEL_X2_FIELD_NUMBER: _ClassVar[int]
        POS_FIELD_NUMBER: _ClassVar[int]
        QUAY_ID_FIELD_NUMBER: _ClassVar[int]
        SECTORS_FIELD_NUMBER: _ClassVar[int]
        SEQ_FIELD_NUMBER: _ClassVar[int]
        SERVICE_DATE_FIELD_NUMBER: _ClassVar[int]
        SLOID_FIELD_NUMBER: _ClassVar[int]
        TRIP_ID_FIELD_NUMBER: _ClassVar[int]
        label: str
        level_x2: int
        pos: Coord
        quay_id: str
        sectors: str
        seq: int
        service_date: str
        sloid: str
        trip_id: str
        def __init__(self, trip_id: _Optional[str] = ..., service_date: _Optional[str] = ..., seq: _Optional[int] = ..., quay_id: _Optional[str] = ..., sloid: _Optional[str] = ..., label: _Optional[str] = ..., sectors: _Optional[str] = ..., pos: _Optional[_Union[Coord, _Mapping]] = ..., level_x2: _Optional[int] = ...) -> None: ...
    ALIGHT_FIELD_NUMBER: _ClassVar[int]
    BOARD_FIELD_NUMBER: _ClassVar[int]
    DURATION_S_FIELD_NUMBER: _ClassVar[int]
    SPARE_S_FIELD_NUMBER: _ClassVar[int]
    STATION_ID_FIELD_NUMBER: _ClassVar[int]
    alight: StationWalk.End
    board: StationWalk.End
    duration_s: int
    spare_s: int
    station_id: str
    def __init__(self, station_id: _Optional[str] = ..., alight: _Optional[_Union[StationWalk.End, _Mapping]] = ..., board: _Optional[_Union[StationWalk.End, _Mapping]] = ..., duration_s: _Optional[int] = ..., spare_s: _Optional[int] = ...) -> None: ...

class StopCall(_message.Message):
    __slots__ = ["aimed_arr", "aimed_dep", "arr", "dep", "live", "occupancy", "on_request", "planned_label", "quay", "seq", "skipped"]
    AIMED_ARR_FIELD_NUMBER: _ClassVar[int]
    AIMED_DEP_FIELD_NUMBER: _ClassVar[int]
    ARR_FIELD_NUMBER: _ClassVar[int]
    DEP_FIELD_NUMBER: _ClassVar[int]
    LIVE_FIELD_NUMBER: _ClassVar[int]
    OCCUPANCY_FIELD_NUMBER: _ClassVar[int]
    ON_REQUEST_FIELD_NUMBER: _ClassVar[int]
    PLANNED_LABEL_FIELD_NUMBER: _ClassVar[int]
    QUAY_FIELD_NUMBER: _ClassVar[int]
    SEQ_FIELD_NUMBER: _ClassVar[int]
    SKIPPED_FIELD_NUMBER: _ClassVar[int]
    aimed_arr: int
    aimed_dep: int
    arr: int
    dep: int
    live: bool
    occupancy: Occupancy
    on_request: bool
    planned_label: str
    quay: Quay
    seq: int
    skipped: bool
    def __init__(self, seq: _Optional[int] = ..., quay: _Optional[_Union[Quay, _Mapping]] = ..., arr: _Optional[int] = ..., dep: _Optional[int] = ..., aimed_arr: _Optional[int] = ..., aimed_dep: _Optional[int] = ..., planned_label: _Optional[str] = ..., skipped: bool = ..., on_request: bool = ..., live: bool = ..., occupancy: _Optional[_Union[Occupancy, _Mapping]] = ...) -> None: ...

class Trip(_message.Message):
    __slots__ = ["calls", "cancelled", "extra", "from_seq", "geometry", "headsign", "headway_s", "line", "live", "live_info", "number", "path", "path_at", "position", "service_date", "straight_hops", "to_seq", "trip_id"]
    CALLS_FIELD_NUMBER: _ClassVar[int]
    CANCELLED_FIELD_NUMBER: _ClassVar[int]
    EXTRA_FIELD_NUMBER: _ClassVar[int]
    FROM_SEQ_FIELD_NUMBER: _ClassVar[int]
    GEOMETRY_FIELD_NUMBER: _ClassVar[int]
    HEADSIGN_FIELD_NUMBER: _ClassVar[int]
    HEADWAY_S_FIELD_NUMBER: _ClassVar[int]
    LINE_FIELD_NUMBER: _ClassVar[int]
    LIVE_FIELD_NUMBER: _ClassVar[int]
    LIVE_INFO_FIELD_NUMBER: _ClassVar[int]
    NUMBER_FIELD_NUMBER: _ClassVar[int]
    PATH_AT_FIELD_NUMBER: _ClassVar[int]
    PATH_FIELD_NUMBER: _ClassVar[int]
    POSITION_FIELD_NUMBER: _ClassVar[int]
    SERVICE_DATE_FIELD_NUMBER: _ClassVar[int]
    STRAIGHT_HOPS_FIELD_NUMBER: _ClassVar[int]
    TO_SEQ_FIELD_NUMBER: _ClassVar[int]
    TRIP_ID_FIELD_NUMBER: _ClassVar[int]
    calls: _containers.RepeatedCompositeFieldContainer[StopCall]
    cancelled: bool
    extra: bool
    from_seq: int
    geometry: str
    headsign: str
    headway_s: int
    line: Line
    live: LiveState
    live_info: LiveInfo
    number: str
    path: str
    path_at: _containers.RepeatedScalarFieldContainer[int]
    position: Position
    service_date: str
    straight_hops: _containers.RepeatedScalarFieldContainer[int]
    to_seq: int
    trip_id: str
    def __init__(self, trip_id: _Optional[str] = ..., service_date: _Optional[str] = ..., line: _Optional[_Union[Line, _Mapping]] = ..., headsign: _Optional[str] = ..., number: _Optional[str] = ..., calls: _Optional[_Iterable[_Union[StopCall, _Mapping]]] = ..., geometry: _Optional[str] = ..., path: _Optional[str] = ..., path_at: _Optional[_Iterable[int]] = ..., straight_hops: _Optional[_Iterable[int]] = ..., live: _Optional[_Union[LiveState, str]] = ..., cancelled: bool = ..., headway_s: _Optional[int] = ..., live_info: _Optional[_Union[LiveInfo, _Mapping]] = ..., position: _Optional[_Union[Position, _Mapping]] = ..., extra: bool = ..., from_seq: _Optional[int] = ..., to_seq: _Optional[int] = ...) -> None: ...

class TripRequest(_message.Message):
    __slots__ = ["date", "id", "t"]
    DATE_FIELD_NUMBER: _ClassVar[int]
    ID_FIELD_NUMBER: _ClassVar[int]
    T_FIELD_NUMBER: _ClassVar[int]
    date: str
    id: str
    t: int
    def __init__(self, id: _Optional[str] = ..., date: _Optional[str] = ..., t: _Optional[int] = ...) -> None: ...

class Vehicle(_message.Message):
    __slots__ = ["arr", "basis", "behind", "dep", "extra", "forecast_dep", "frac", "heading", "headsign", "line", "live", "live_info", "next_seq", "next_stop", "onward", "point", "service_date", "to", "trip_id", "way"]
    ARR_FIELD_NUMBER: _ClassVar[int]
    BASIS_FIELD_NUMBER: _ClassVar[int]
    BEHIND_FIELD_NUMBER: _ClassVar[int]
    DEP_FIELD_NUMBER: _ClassVar[int]
    EXTRA_FIELD_NUMBER: _ClassVar[int]
    FORECAST_DEP_FIELD_NUMBER: _ClassVar[int]
    FRAC_FIELD_NUMBER: _ClassVar[int]
    FROM_FIELD_NUMBER: _ClassVar[int]
    HEADING_FIELD_NUMBER: _ClassVar[int]
    HEADSIGN_FIELD_NUMBER: _ClassVar[int]
    LINE_FIELD_NUMBER: _ClassVar[int]
    LIVE_FIELD_NUMBER: _ClassVar[int]
    LIVE_INFO_FIELD_NUMBER: _ClassVar[int]
    NEXT_SEQ_FIELD_NUMBER: _ClassVar[int]
    NEXT_STOP_FIELD_NUMBER: _ClassVar[int]
    ONWARD_FIELD_NUMBER: _ClassVar[int]
    POINT_FIELD_NUMBER: _ClassVar[int]
    SERVICE_DATE_FIELD_NUMBER: _ClassVar[int]
    TO_FIELD_NUMBER: _ClassVar[int]
    TRIP_ID_FIELD_NUMBER: _ClassVar[int]
    WAY_FIELD_NUMBER: _ClassVar[int]
    arr: int
    basis: Basis
    behind: HopWay
    dep: int
    extra: bool
    forecast_dep: int
    frac: float
    heading: float
    headsign: str
    line: Line
    live: LiveState
    live_info: LiveInfo
    next_seq: int
    next_stop: str
    onward: Onward
    point: Coord
    service_date: str
    to: Coord
    trip_id: str
    way: HopWay
    def __init__(self, trip_id: _Optional[str] = ..., service_date: _Optional[str] = ..., line: _Optional[_Union[Line, _Mapping]] = ..., headsign: _Optional[str] = ..., to: _Optional[_Union[Coord, _Mapping]] = ..., dep: _Optional[int] = ..., arr: _Optional[int] = ..., next_stop: _Optional[str] = ..., next_seq: _Optional[int] = ..., live: _Optional[_Union[LiveState, str]] = ..., frac: _Optional[float] = ..., basis: _Optional[_Union[Basis, str]] = ..., live_info: _Optional[_Union[LiveInfo, _Mapping]] = ..., extra: bool = ..., way: _Optional[_Union[HopWay, _Mapping]] = ..., point: _Optional[_Union[Coord, _Mapping]] = ..., heading: _Optional[float] = ..., onward: _Optional[_Union[Onward, _Mapping]] = ..., behind: _Optional[_Union[HopWay, _Mapping]] = ..., forecast_dep: _Optional[int] = ..., **kwargs) -> None: ...

class VehiclesRequest(_message.Message):
    __slots__ = ["bbox", "t"]
    BBOX_FIELD_NUMBER: _ClassVar[int]
    T_FIELD_NUMBER: _ClassVar[int]
    bbox: BBox
    t: int
    def __init__(self, bbox: _Optional[_Union[BBox, _Mapping]] = ..., t: _Optional[int] = ...) -> None: ...

class VehiclesResponse(_message.Message):
    __slots__ = ["t", "vehicles"]
    T_FIELD_NUMBER: _ClassVar[int]
    VEHICLES_FIELD_NUMBER: _ClassVar[int]
    t: int
    vehicles: _containers.RepeatedCompositeFieldContainer[Vehicle]
    def __init__(self, t: _Optional[int] = ..., vehicles: _Optional[_Iterable[_Union[Vehicle, _Mapping]]] = ...) -> None: ...

class Via(_message.Message):
    __slots__ = ["place", "stay_s"]
    PLACE_FIELD_NUMBER: _ClassVar[int]
    STAY_S_FIELD_NUMBER: _ClassVar[int]
    place: PlaceRef
    stay_s: int
    def __init__(self, stay_s: _Optional[int] = ..., place: _Optional[_Union[PlaceRef, _Mapping]] = ...) -> None: ...

class Walk(_message.Message):
    __slots__ = ["approx_end", "approx_start", "approximate", "arr", "climb_m", "closed_m", "covered", "dep", "descent_m", "distance_m", "door", "duration_s", "escalators", "flatter", "geometry", "kind", "levels", "lifts", "network", "no_step_free_door", "official_min_s", "slack_s", "stairs_down", "stairs_up", "start_door", "step_free", "steps", "to", "unmapped_level_changes"]
    APPROXIMATE_FIELD_NUMBER: _ClassVar[int]
    APPROX_END_FIELD_NUMBER: _ClassVar[int]
    APPROX_START_FIELD_NUMBER: _ClassVar[int]
    ARR_FIELD_NUMBER: _ClassVar[int]
    CLIMB_M_FIELD_NUMBER: _ClassVar[int]
    CLOSED_M_FIELD_NUMBER: _ClassVar[int]
    COVERED_FIELD_NUMBER: _ClassVar[int]
    DEP_FIELD_NUMBER: _ClassVar[int]
    DESCENT_M_FIELD_NUMBER: _ClassVar[int]
    DISTANCE_M_FIELD_NUMBER: _ClassVar[int]
    DOOR_FIELD_NUMBER: _ClassVar[int]
    DURATION_S_FIELD_NUMBER: _ClassVar[int]
    ESCALATORS_FIELD_NUMBER: _ClassVar[int]
    FLATTER_FIELD_NUMBER: _ClassVar[int]
    FROM_FIELD_NUMBER: _ClassVar[int]
    GEOMETRY_FIELD_NUMBER: _ClassVar[int]
    KIND_FIELD_NUMBER: _ClassVar[int]
    LEVELS_FIELD_NUMBER: _ClassVar[int]
    LIFTS_FIELD_NUMBER: _ClassVar[int]
    NETWORK_FIELD_NUMBER: _ClassVar[int]
    NO_STEP_FREE_DOOR_FIELD_NUMBER: _ClassVar[int]
    OFFICIAL_MIN_S_FIELD_NUMBER: _ClassVar[int]
    SLACK_S_FIELD_NUMBER: _ClassVar[int]
    STAIRS_DOWN_FIELD_NUMBER: _ClassVar[int]
    STAIRS_UP_FIELD_NUMBER: _ClassVar[int]
    START_DOOR_FIELD_NUMBER: _ClassVar[int]
    STEPS_FIELD_NUMBER: _ClassVar[int]
    STEP_FREE_FIELD_NUMBER: _ClassVar[int]
    TO_FIELD_NUMBER: _ClassVar[int]
    UNMAPPED_LEVEL_CHANGES_FIELD_NUMBER: _ClassVar[int]
    approx_end: int
    approx_start: int
    approximate: bool
    arr: int
    climb_m: int
    closed_m: int
    covered: _containers.RepeatedCompositeFieldContainer[Covered]
    dep: int
    descent_m: int
    distance_m: int
    door: WalkDoor
    duration_s: int
    escalators: int
    flatter: FlatterWay
    geometry: str
    kind: WalkKind
    levels: _containers.RepeatedCompositeFieldContainer[Floor]
    lifts: int
    network: Range
    no_step_free_door: bool
    official_min_s: int
    slack_s: int
    stairs_down: int
    stairs_up: int
    start_door: WalkDoor
    step_free: bool
    steps: _containers.RepeatedCompositeFieldContainer[WalkStep]
    to: WalkPoint
    unmapped_level_changes: int
    def __init__(self, kind: _Optional[_Union[WalkKind, str]] = ..., to: _Optional[_Union[WalkPoint, _Mapping]] = ..., dep: _Optional[int] = ..., arr: _Optional[int] = ..., duration_s: _Optional[int] = ..., distance_m: _Optional[int] = ..., climb_m: _Optional[int] = ..., descent_m: _Optional[int] = ..., flatter: _Optional[_Union[FlatterWay, _Mapping]] = ..., stairs_up: _Optional[int] = ..., stairs_down: _Optional[int] = ..., lifts: _Optional[int] = ..., escalators: _Optional[int] = ..., step_free: bool = ..., unmapped_level_changes: _Optional[int] = ..., closed_m: _Optional[int] = ..., slack_s: _Optional[int] = ..., official_min_s: _Optional[int] = ..., approximate: bool = ..., geometry: _Optional[str] = ..., levels: _Optional[_Iterable[_Union[Floor, _Mapping]]] = ..., steps: _Optional[_Iterable[_Union[WalkStep, _Mapping]]] = ..., door: _Optional[_Union[WalkDoor, _Mapping]] = ..., start_door: _Optional[_Union[WalkDoor, _Mapping]] = ..., covered: _Optional[_Iterable[_Union[Covered, _Mapping]]] = ..., approx_start: _Optional[int] = ..., approx_end: _Optional[int] = ..., network: _Optional[_Union[Range, _Mapping]] = ..., no_step_free_door: bool = ..., **kwargs) -> None: ...

class WalkDoor(_message.Message):
    __slots__ = ["addr", "kind", "pos", "wheelchair"]
    ADDR_FIELD_NUMBER: _ClassVar[int]
    KIND_FIELD_NUMBER: _ClassVar[int]
    POS_FIELD_NUMBER: _ClassVar[int]
    WHEELCHAIR_FIELD_NUMBER: _ClassVar[int]
    addr: str
    kind: DoorKind
    pos: Coord
    wheelchair: Wheelchair
    def __init__(self, pos: _Optional[_Union[Coord, _Mapping]] = ..., kind: _Optional[_Union[DoorKind, str]] = ..., addr: _Optional[str] = ..., wheelchair: _Optional[_Union[Wheelchair, str]] = ...) -> None: ...

class WalkPoint(_message.Message):
    __slots__ = ["name", "pos", "quay"]
    NAME_FIELD_NUMBER: _ClassVar[int]
    POS_FIELD_NUMBER: _ClassVar[int]
    QUAY_FIELD_NUMBER: _ClassVar[int]
    name: str
    pos: Coord
    quay: Quay
    def __init__(self, name: _Optional[str] = ..., pos: _Optional[_Union[Coord, _Mapping]] = ..., quay: _Optional[_Union[Quay, _Mapping]] = ...) -> None: ...

class WalkRequest(_message.Message):
    __slots__ = ["limit_s", "options", "time", "to"]
    FROM_FIELD_NUMBER: _ClassVar[int]
    LIMIT_S_FIELD_NUMBER: _ClassVar[int]
    OPTIONS_FIELD_NUMBER: _ClassVar[int]
    TIME_FIELD_NUMBER: _ClassVar[int]
    TO_FIELD_NUMBER: _ClassVar[int]
    limit_s: float
    options: PlanOptions
    time: int
    to: PlaceRef
    def __init__(self, to: _Optional[_Union[PlaceRef, _Mapping]] = ..., options: _Optional[_Union[PlanOptions, _Mapping]] = ..., limit_s: _Optional[float] = ..., time: _Optional[int] = ..., **kwargs) -> None: ...

class WalkStep(_message.Message):
    __slots__ = ["dist_m", "dur_s", "kind", "level", "name", "text", "to", "to_level"]
    DIST_M_FIELD_NUMBER: _ClassVar[int]
    DUR_S_FIELD_NUMBER: _ClassVar[int]
    FROM_FIELD_NUMBER: _ClassVar[int]
    KIND_FIELD_NUMBER: _ClassVar[int]
    LEVEL_FIELD_NUMBER: _ClassVar[int]
    NAME_FIELD_NUMBER: _ClassVar[int]
    TEXT_FIELD_NUMBER: _ClassVar[int]
    TO_FIELD_NUMBER: _ClassVar[int]
    TO_LEVEL_FIELD_NUMBER: _ClassVar[int]
    dist_m: int
    dur_s: int
    kind: WalkStepKind
    level: float
    name: str
    text: str
    to: int
    to_level: float
    def __init__(self, kind: _Optional[_Union[WalkStepKind, str]] = ..., text: _Optional[str] = ..., dist_m: _Optional[int] = ..., dur_s: _Optional[int] = ..., name: _Optional[str] = ..., level: _Optional[float] = ..., to_level: _Optional[float] = ..., to: _Optional[int] = ..., **kwargs) -> None: ...

class Wanted(_message.Message):
    __slots__ = ["rides"]
    RIDES_FIELD_NUMBER: _ClassVar[int]
    rides: str
    def __init__(self, rides: _Optional[str] = ...) -> None: ...

class WantedChange(_message.Message):
    __slots__ = ["dep", "dep_now", "line_now", "stop"]
    DEP_FIELD_NUMBER: _ClassVar[int]
    DEP_NOW_FIELD_NUMBER: _ClassVar[int]
    LINE_NOW_FIELD_NUMBER: _ClassVar[int]
    STOP_FIELD_NUMBER: _ClassVar[int]
    dep: int
    dep_now: int
    line_now: str
    stop: str
    def __init__(self, stop: _Optional[str] = ..., dep: _Optional[int] = ..., dep_now: _Optional[int] = ..., line_now: _Optional[str] = ...) -> None: ...

class Mode(int, metaclass=_enum_type_wrapper.EnumTypeWrapper):
    __slots__ = []

class PlaceKind(int, metaclass=_enum_type_wrapper.EnumTypeWrapper):
    __slots__ = []

class Compass(int, metaclass=_enum_type_wrapper.EnumTypeWrapper):
    __slots__ = []

class SideOf(int, metaclass=_enum_type_wrapper.EnumTypeWrapper):
    __slots__ = []

class QuayNoun(int, metaclass=_enum_type_wrapper.EnumTypeWrapper):
    __slots__ = []

class QuayPrecision(int, metaclass=_enum_type_wrapper.EnumTypeWrapper):
    __slots__ = []

class QuayAccess(int, metaclass=_enum_type_wrapper.EnumTypeWrapper):
    __slots__ = []

class OccupancyLevel(int, metaclass=_enum_type_wrapper.EnumTypeWrapper):
    __slots__ = []

class LiveState(int, metaclass=_enum_type_wrapper.EnumTypeWrapper):
    __slots__ = []

class LiveSource(int, metaclass=_enum_type_wrapper.EnumTypeWrapper):
    __slots__ = []

class ObservedKind(int, metaclass=_enum_type_wrapper.EnumTypeWrapper):
    __slots__ = []

class PositionState(int, metaclass=_enum_type_wrapper.EnumTypeWrapper):
    __slots__ = []

class Basis(int, metaclass=_enum_type_wrapper.EnumTypeWrapper):
    __slots__ = []

class Bound(int, metaclass=_enum_type_wrapper.EnumTypeWrapper):
    __slots__ = []

class DueState(int, metaclass=_enum_type_wrapper.EnumTypeWrapper):
    __slots__ = []

class IdentifyResult(int, metaclass=_enum_type_wrapper.EnumTypeWrapper):
    __slots__ = []

class LineEvidence(int, metaclass=_enum_type_wrapper.EnumTypeWrapper):
    __slots__ = []

class MatchReason(int, metaclass=_enum_type_wrapper.EnumTypeWrapper):
    __slots__ = []

class Stairs(int, metaclass=_enum_type_wrapper.EnumTypeWrapper):
    __slots__ = []

class Hills(int, metaclass=_enum_type_wrapper.EnumTypeWrapper):
    __slots__ = []

class ChangeLevel(int, metaclass=_enum_type_wrapper.EnumTypeWrapper):
    __slots__ = []

class StopCover(int, metaclass=_enum_type_wrapper.EnumTypeWrapper):
    __slots__ = []

class AlertSeverity(int, metaclass=_enum_type_wrapper.EnumTypeWrapper):
    __slots__ = []

class AlertKind(int, metaclass=_enum_type_wrapper.EnumTypeWrapper):
    __slots__ = []

class Bikes(int, metaclass=_enum_type_wrapper.EnumTypeWrapper):
    __slots__ = []

class WalkKind(int, metaclass=_enum_type_wrapper.EnumTypeWrapper):
    __slots__ = []

class WalkStepKind(int, metaclass=_enum_type_wrapper.EnumTypeWrapper):
    __slots__ = []

class DoorKind(int, metaclass=_enum_type_wrapper.EnumTypeWrapper):
    __slots__ = []

class Wheelchair(int, metaclass=_enum_type_wrapper.EnumTypeWrapper):
    __slots__ = []

class CoverKind(int, metaclass=_enum_type_wrapper.EnumTypeWrapper):
    __slots__ = []

class ReachVia(int, metaclass=_enum_type_wrapper.EnumTypeWrapper):
    __slots__ = []

class Feed(int, metaclass=_enum_type_wrapper.EnumTypeWrapper):
    __slots__ = []
