/// What a face of a level is made of: `LevelShader`'s table has the same order.
nonisolated enum LevelTone: UInt8, Sendable, CaseIterable {
    case floor, platform, side, wall, top, room, roof, step, riser, belt, arrow, rail, track, line, post, pane, pillar,
         rim, soil
    /// The ground cut open between the corridors, and the street beside a hall.
    case earth
    /// The rounded edge of the cut round the place one looks into (`LevelRim`).
    case lip
}

/// A corner as the graphics chip gets it: 16 bytes.
nonisolated struct LevelVertex: BitwiseCopyable, Equatable, Sendable {
    /// Steps of `LevelMesh.step` round the model's origin, and over level 0.
    var x: Int16 = 0, y: Int16 = 0, z: Int16 = 0
    var tone: UInt8 = 0, pad: UInt8 = 0
    var nx: Int8 = 0, ny: Int8 = 0, nz: Int8 = 127, pad2: Int8 = 0
    /// Of a track: 1/32 m along, 1/512 of half the gauge across. Of all else `v` is the height over the floor, 1/32 m. Of the cut round it (`LevelRim`) the normal is the way inwards and `u` the height of the land over the ground there, 1/32 m; of the edge on it how far a face is turned up from the normal, 1/1000.
    var u: Int16 = 0, v: Int16 = 0
}
