// Check the address-based argument buffer path used by modern D3D translators.
import Foundation
import Metal
guard let device = MTLCreateSystemDefaultDevice(),
      let input = device.makeBuffer(length: 16384, options: .storageModeShared),
      let indirection = device.makeBuffer(length: 16384, options: .storageModeShared),
      let result = device.makeBuffer(length: 16384, options: .storageModeShared) else { fatalError("No GPU") }
print("Device", device.name, "Apple7", device.supportsFamily(.apple7), "tier2", device.argumentBuffersSupport == .tier2,
      "nonzero address", input.gpuAddress > 0, "distinct", Set([input.gpuAddress, indirection.gpuAddress, result.gpuAddress]).count == 3)
guard device.argumentBuffersSupport == .tier2 && input.gpuAddress != 0 else {
    print("Direct Metal GPU addresses unavailable")
    exit(0)
}
let library = try device.makeLibrary(source: """
#include <metal_stdlib>
using namespace metal;
struct Table { device const uint* input [[id(0)]]; };
kernel void read_args(constant Table& args [[buffer(0)]], device uint* result [[buffer(1)]]) {
    result[0] = *args.input;
}
""", options: nil)
let pipeline = try device.makeComputePipelineState(function: library.makeFunction(name: "read_args")!)
let queue = device.makeCommandQueue()!
indirection.contents().storeBytes(of: input.gpuAddress, as: UInt64.self)
for value in [UInt32(19), 33, 98, 221] {
    input.contents().storeBytes(of: value, as: UInt32.self)
    let cmd = queue.makeCommandBuffer()!
    let enc = cmd.makeComputeCommandEncoder()!
    enc.setComputePipelineState(pipeline)
    enc.setBuffer(indirection, offset: 0, index: 0)
    enc.setBuffer(result, offset: 0, index: 1)
    enc.useResource(input, usage: .read)
    enc.dispatchThreads(.init(width: 1, height: 1, depth: 1), threadsPerThreadgroup: .init(width: 1, height: 1, depth: 1))
    enc.endEncoding()
    cmd.commit()
    cmd.waitUntilCompleted()
    let actual = result.contents().load(as: UInt32.self)
    print("Table read", actual, "expected", value, "state", cmd.status.rawValue)
    guard actual == value, cmd.status == .completed else { break }
}
