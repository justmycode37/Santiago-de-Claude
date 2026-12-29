// LOGIC_TEST
import Metal
import simd
import Testing
@testable import Santiago

/// Verifies every Swift struct passed to Metal (`setVertexBytes`/`setFragmentBytes`/`WorldRing`) has
/// `MemoryLayout<T>.size == MemoryLayout<T>.stride == shader sizeof(T)` so neither Metal nor ASan
/// reads unallocated tail padding off the stack.
@MainActor struct MetalBufferLayoutTests {
    @Test func swiftSizeMatchesStrideAndShaderStructSize() throws {
        func check<T>(_ type: T.Type, metalSize: Int, _ name: String) {
            #expect(
                MemoryLayout<T>.size == MemoryLayout<T>.stride,
                "\(name): size (\(MemoryLayout<T>.size)) != stride (\(MemoryLayout<T>.stride))"
            )
            #expect(
                MemoryLayout<T>.stride == metalSize,
                "\(name): stride (\(MemoryLayout<T>.stride)) != Metal sizeof (\(metalSize))"
            )
        }

        // All structs passed to setVertexBytes / setFragmentBytes with `.stride`
        check(WorldSoftness.self, metalSize: 80, "WorldSoftness / Soft")
        check(WorldPlace.self, metalSize: 48, "WorldPlace / Place")
        check(NameShader.Now.self, metalSize: 48, "NameShader.Now / Now")
        check(LandmarkPart.Placing.self, metalSize: 32, "LandmarkPart.Placing / Model")
        check(WorldUniforms.self, metalSize: 256, "WorldUniforms / World")
        check(SIMD2<Float>.self, metalSize: 8, "SIMD2<Float> / float2")

        // Ring/buffer structs shared with shaders
        check(NameShader.Name.self, metalSize: 64, "NameShader.Name / Name")
        check(GroundShader.Head.self, metalSize: 96, "GroundShader.Head")
        check(GroundShader.Level.self, metalSize: 24, "GroundShader.Level / GroundLevel")
        check(LandPlace.self, metalSize: 64, "LandPlace")
        // (a colour, eight numbers, the paper and the ends)
        check(LineLook.self, metalSize: 80, "LineLook / Look")
        check(LineShader.Corner.self, metalSize: 28, "LineShader.Corner / Corner")

        // Also compile the Metal shader sources to enforce every C++ static_assert(sizeof(...) == ...).
        if let device = MTLCreateSystemDefaultDevice() {
            let options = MTLCompileOptions()
            options.mathMode = .fast
            _ = try device.makeLibrary(source: WorldShaders.common + WorldShaders.compose, options: options)
            _ = try device.makeLibrary(source: WorldShaders.common + NameShader.source, options: options)
            _ = try device.makeLibrary(source: WorldShaders.common + LandmarkShader.source, options: options)
            _ = try device.makeLibrary(source: WorldShaders.common + LineShader.source, options: options)
        }
    }
}
