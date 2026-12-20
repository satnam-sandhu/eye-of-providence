import Foundation
@testable import EyeOfProvidenceCore
import Testing

@Suite("DockerSocketLocator")
struct DockerSocketLocatorTests {
    private let home = URL(fileURLWithPath: "/Users/tester")

    @Test("Candidates follow the documented order and ignore remote DOCKER_HOST values")
    func candidateOrder() {
        let defaults = DockerSocketLocator.candidates(environment: [:], homeDirectory: home)
        #expect(defaults == [
            "/Users/tester/.docker/run/docker.sock",
            "/Users/tester/.orbstack/run/docker.sock",
            "/Users/tester/.colima/default/docker.sock",
            "/var/run/docker.sock",
        ])

        let tcp = DockerSocketLocator.candidates(environment: ["DOCKER_HOST": "tcp://10.0.0.5:2375"], homeDirectory: home)
        #expect(tcp == defaults)

        let custom = DockerSocketLocator.candidates(environment: ["DOCKER_HOST": "unix:///tmp/custom.sock"], homeDirectory: home)
        #expect(custom.first == "/tmp/custom.sock")
        #expect(custom.count == 5)
    }

    @Test("Duplicate candidate paths are removed while preserving order")
    func dedupe() {
        let environment = ["DOCKER_HOST": "unix:///Users/tester/.docker/run/docker.sock"]
        let candidates = DockerSocketLocator.candidates(environment: environment, homeDirectory: home)
        #expect(candidates == [
            "/Users/tester/.docker/run/docker.sock",
            "/Users/tester/.orbstack/run/docker.sock",
            "/Users/tester/.colima/default/docker.sock",
            "/var/run/docker.sock",
        ])
    }

    @Test("Discovery picks the first connectable socket")
    func discover() {
        let orbstack = "/Users/tester/.orbstack/run/docker.sock"
        let found = DockerSocketLocator.discover(
            environment: [:],
            homeDirectory: home,
            isConnectable: { $0 == orbstack || $0 == "/Users/tester/.docker/run/docker.sock" }
        )
        #expect(found == "/Users/tester/.docker/run/docker.sock")

        let onlyOrbstack = DockerSocketLocator.discover(
            environment: [:],
            homeDirectory: home,
            isConnectable: { $0 == orbstack }
        )
        #expect(onlyOrbstack == orbstack)

        let none = DockerSocketLocator.discover(environment: [:], homeDirectory: home, isConnectable: { _ in false })
        #expect(none == nil)
    }

    @Test("Engine labels")
    func labels() {
        #expect(DockerSocketLocator.engineLabel(forSocketPath: "/Users/x/.docker/run/docker.sock") == "Docker Desktop VM")
        #expect(DockerSocketLocator.engineLabel(forSocketPath: "/var/run/docker.sock") == "Docker Desktop VM")
        #expect(DockerSocketLocator.engineLabel(forSocketPath: "/Users/x/.orbstack/run/docker.sock") == "OrbStack VM")
        #expect(DockerSocketLocator.engineLabel(forSocketPath: "/Users/x/.colima/default/docker.sock") == "Colima VM")
        #expect(DockerSocketLocator.engineLabel(forSocketPath: "/Users/x/.rd/docker.sock") == "Docker Desktop VM")
    }
}

@Suite("DockerResponseParser")
struct DockerResponseParserTests {
    @Test("Container list uses compose service names and keeps only running containers")
    func containerList() throws {
        let json = """
        [
          {"Id":"aaa111","Names":["/helix-clickhouse"],"Image":"clickhouse/clickhouse-server:24.12",
           "Labels":{"com.docker.compose.project":"helix","com.docker.compose.service":"clickhouse"},"State":"running"},
          {"Id":"bbb222","Names":["/standalone-redis"],"Image":"redis:7","Labels":{},"State":"running"},
          {"Id":"ccc333","Names":["/helix-postgres"],"Image":"pgvector/pgvector:pg16",
           "Labels":{"com.docker.compose.project":"helix","com.docker.compose.service":"postgres"},"State":"exited"},
          {"Id":"ddd444555666777","Names":[],"Image":"busybox","State":"running"}
        ]
        """
        let containers = try DockerResponseParser.parseContainerList(Data(json.utf8))
        #expect(containers.count == 3)
        #expect(containers[0].id == "aaa111")
        #expect(containers[0].displayName == "clickhouse")
        #expect(containers[0].composeService == "clickhouse")
        #expect(containers[0].composeProject == "helix")
        #expect(containers[1].displayName == "standalone-redis")
        #expect(containers[1].composeService == nil)
        #expect(containers[1].composeProject == nil)
        #expect(containers[2].displayName == "ddd444555666")
        #expect(containers[2].state == "running")
    }

    @Test("Malformed container list throws")
    func malformedList() {
        #expect(throws: (any Error).self) {
            _ = try DockerResponseParser.parseContainerList(Data("not json".utf8))
        }
    }
}

@Suite("DockerStatsParser")
struct DockerStatsParserTests {
    /// Shaped like a real Docker Engine 29.x response captured on an M5 Air.
    static let statsJSON = """
    {
      "read": "2026-12-20T03:50:00Z",
      "preread": "2026-12-20T03:49:59Z",
      "pids_stats": {"current": 43},
      "blkio_stats": {"io_service_bytes_recursive": [
        {"major": 254, "minor": 0, "op": "read", "value": 445313024},
        {"major": 254, "minor": 0, "op": "write", "value": 4357591040},
        {"major": 254, "minor": 0, "op": "Total", "value": 4802904064}
      ]},
      "cpu_stats": {"cpu_usage": {"total_usage": 1022100709000}, "system_cpu_usage": 1382140990000000, "online_cpus": 10},
      "precpu_stats": {"cpu_usage": {"total_usage": 1022089512000}, "system_cpu_usage": 1382130930000000, "online_cpus": 10},
      "memory_stats": {"usage": 340512768, "limit": 8319438848, "stats": {
        "inactive_file": 40000000, "total_inactive_file": 45000000, "cache": 50000000, "anon": 200000000
      }},
      "name": "/helix-postgres",
      "id": "07678113aed53ee4b2db1fe18c773f751cfb6d431b1c21c2eb3271e97dae0924",
      "networks": {
        "eth0": {"rx_bytes": 1072116219, "tx_bytes": 2073437117},
        "eth1": {"rx_bytes": 1000, "tx_bytes": 2000}
      }
    }
    """

    @Test("CPU follows the Docker CLI formula (one core = 100%)")
    func cpuFormula() throws {
        let stats = try #require(DockerStatsParser.parse(Data(Self.statsJSON.utf8)))
        let cpuDelta = 1_022_100_709_000.0 - 1_022_089_512_000.0
        let systemDelta = 1_382_140_990_000_000.0 - 1_382_130_930_000_000.0
        let expected = (cpuDelta / systemDelta) * 10.0 * 100.0
        #expect(abs(stats.cpuPercent - expected) < 0.0001)
        #expect(abs(stats.cpuPercent - 1.11302) < 0.001)
    }

    @Test("Memory subtracts inactive file cache (total_inactive_file preferred)")
    func memory() throws {
        let stats = try #require(DockerStatsParser.parse(Data(Self.statsJSON.utf8)))
        #expect(stats.memoryBytes == 340_512_768 - 45_000_000)
        #expect(stats.memoryLimitBytes == 8_319_438_848)
    }

    @Test("Network sums interfaces; block I/O sums read/write ops; pids parsed")
    func networkBlockPids() throws {
        let stats = try #require(DockerStatsParser.parse(Data(Self.statsJSON.utf8)))
        #expect(stats.networkRxBytes == 1_072_116_219 + 1_000)
        #expect(stats.networkTxBytes == 2_073_437_117 + 2_000)
        #expect(stats.blockReadBytes == 445_313_024)
        #expect(stats.blockWriteBytes == 4_357_591_040)
        #expect(stats.pids == 43)
        #expect(stats.containerID == "07678113aed53ee4b2db1fe18c773f751cfb6d431b1c21c2eb3271e97dae0924")
    }

    @Test("CPU% is clamped to online CPUs × 100 when Docker streaming stats jitter above capacity")
    func cpuClamp() throws {
        // Δcpu = 8,000,000 > Δsystem = 1,000,000 → raw ratio 8, which would
        // report 8,000% on a 10-vCPU engine (the 1,111% class of artifact).
        let json = """
        {"id":"x",
         "cpu_stats":{"cpu_usage":{"total_usage":9000000},"system_cpu_usage":1000000,"online_cpus":10},
         "precpu_stats":{"cpu_usage":{"total_usage":1000000},"system_cpu_usage":0},
         "memory_stats":{"usage":0,"limit":0,"stats":{}}}
        """
        let stats = try #require(DockerStatsParser.parse(Data(json.utf8)))
        #expect(stats.cpuPercent == 1000.0)

        // Sustained legitimate values below the ceiling are untouched:
        // Δcpu = 200,000 of Δsystem = 1,000,000 across 10 vCPUs → 0.2 × 10 = 200%.
        let busy = """
        {"id":"x",
         "cpu_stats":{"cpu_usage":{"total_usage":1200000},"system_cpu_usage":1000000,"online_cpus":10},
         "precpu_stats":{"cpu_usage":{"total_usage":1000000},"system_cpu_usage":0},
         "memory_stats":{"usage":0,"limit":0,"stats":{}}}
        """
        let twoCores = try #require(DockerStatsParser.parse(Data(busy.utf8)))
        #expect(abs(twoCores.cpuPercent - 200.0) < 0.0001)
    }

    @Test("Fallback cache fields and missing sections degrade safely")
    func fallbacks() throws {
        let cgroupV1 = """
        {"id":"x","cpu_stats":{"cpu_usage":{"total_usage":500,"percpu_usage":[250,250]},"system_cpu_usage":2000},
         "precpu_stats":{"cpu_usage":{"total_usage":100},"system_cpu_usage":1000},
         "memory_stats":{"usage":1000,"limit":2000,"stats":{"cache":300}}}
        """
        let stats = try #require(DockerStatsParser.parse(Data(cgroupV1.utf8)))
        // percpu_usage length is used when online_cpus is absent: 400/1000 * 2 * 100 = 80.
        #expect(abs(stats.cpuPercent - 80.0) < 0.0001)
        #expect(stats.memoryBytes == 700)
        #expect(stats.networkRxBytes == 0)
        #expect(stats.blockReadBytes == 0)
        #expect(stats.pids == 0)

        // No previous sample → 0%, not NaN/infinity.
        let firstSample = """
        {"id":"x","cpu_stats":{"cpu_usage":{"total_usage":500},"system_cpu_usage":2000,"online_cpus":8},
         "memory_stats":{"usage":1000,"limit":2000,"stats":{}}}
        """
        let zero = try #require(DockerStatsParser.parse(Data(firstSample.utf8)))
        #expect(zero.cpuPercent == 0)

        // Garbage is rejected.
        #expect(DockerStatsParser.parse(Data("nope".utf8)) == nil)

        // Cache larger than usage is clamped instead of underflowing.
        let weird = """
        {"id":"x","cpu_stats":{"cpu_usage":{"total_usage":0},"system_cpu_usage":0},
         "precpu_stats":{"cpu_usage":{"total_usage":0},"system_cpu_usage":0},
         "memory_stats":{"usage":100,"limit":200,"stats":{"inactive_file":500}}}
        """
        let clamped = try #require(DockerStatsParser.parse(Data(weird.utf8)))
        #expect(clamped.memoryBytes == 100)
    }
}

@Suite("HTTP chunking and JSON streaming")
struct DockerWireParsingTests {
    private func chunked(_ payload: String, chunkSize: Int) -> [UInt8] {
        var output = ""
        var index = payload.startIndex
        while index < payload.endIndex {
            let end = payload.index(index, offsetBy: chunkSize, limitedBy: payload.endIndex) ?? payload.endIndex
            let chunk = payload[index..<end]
            output += String(chunk.utf8.count, radix: 16) + "\r\n" + chunk + "\r\n"
            index = end
        }
        output += "0\r\n\r\n"
        return Array(output.utf8)
    }

    @Test("Incremental chunked decoder handles splits at arbitrary byte boundaries")
    func chunkedDecoder() {
        let payload = #"{"id":"abc","n":1}{"id":"abc","n":2}"#
        let wire = chunked(payload, chunkSize: 7)
        var decoder = IncrementalChunkedDecoder()
        var decoded: [UInt8] = []
        // Feed one byte at a time to exercise every boundary.
        for byte in wire {
            decoded.append(contentsOf: decoder.feed([byte]))
        }
        #expect(String(decoding: decoded, as: UTF8.self) == payload)
        #expect(decoder.finished)
    }

    @Test("JSON extractor yields complete objects from fragmented streams")
    func jsonExtractor() throws {
        let stream = #"{"a":"}"}{"b":{"c":1},"s":"x\"}"}{"d":true}"#
        let bytes = Array(stream.utf8)
        var extractor = JSONObjectExtractor()
        var objects: [Data] = []
        // Split inside strings and nested objects.
        for part in [bytes[0..<5], bytes[5..<12], bytes[12..<20], bytes[20...]] {
            objects.append(contentsOf: extractor.feed(Array(part)))
        }
        #expect(objects.count == 3)
        let first = try JSONSerialization.jsonObject(with: objects[0]) as? [String: Any]
        let second = try JSONSerialization.jsonObject(with: objects[1]) as? [String: Any]
        let third = try JSONSerialization.jsonObject(with: objects[2]) as? [String: Any]
        #expect(first?["a"] as? String == "}")
        #expect((second?["b"] as? [String: Any])?["c"] as? Int == 1)
        #expect(second?["s"] as? String == "x\"}")
        #expect(third?["d"] as? Bool == true)
    }

    @Test("One-shot HTTP response parsing: content-length, chunked and errors")
    func oneShotHTTP() throws {
        let contentLength = Array("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 8\r\n\r\n{\"ok\":1}trailing".utf8)
        #expect(try UnixHTTPClient.parseOneShotResponse(contentLength) == Data("{\"ok\":1}".utf8))

        var chunkedResponse = Array("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n".utf8)
        chunkedResponse.append(contentsOf: chunked("hello world", chunkSize: 4))
        #expect(try UnixHTTPClient.parseOneShotResponse(chunkedResponse) == Data("hello world".utf8))

        let notFound = Array("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n".utf8)
        #expect(throws: UnixHTTPError.status(404)) {
            _ = try UnixHTTPClient.parseOneShotResponse(notFound)
        }

        #expect(throws: UnixHTTPError.badResponse) {
            _ = try UnixHTTPClient.parseOneShotResponse(Array("garbage".utf8))
        }
    }
}

@Suite("DockerProcessMatcher")
struct DockerProcessMatcherTests {
    @Test("Processes inside engine locations are matched directly")
    func directMatches() {
        let backend = DockerProcessMatcher.directMatch(
            name: "com.docker.backend",
            executablePath: "/Applications/Docker.app/Contents/MacOS/com.docker.backend"
        )
        #expect(backend == .init(label: "Docker Desktop VM", bundlePath: "/Applications/Docker.app"))

        let virtualization = DockerProcessMatcher.directMatch(
            name: "com.docker.virtualization",
            executablePath: "/Applications/Docker.app/Contents/MacOS/com.docker.virtualization"
        )
        #expect(virtualization?.label == "Docker Desktop VM")

        let orbstack = DockerProcessMatcher.directMatch(
            name: "OrbStack Helper",
            executablePath: "/Applications/OrbStack.app/Contents/MacOS/OrbStack Helper"
        )
        #expect(orbstack?.label == "OrbStack VM")

        let colima = DockerProcessMatcher.directMatch(
            name: "qemu-system-aarch64",
            executablePath: "/Users/dev/.colima/_lima/colima/qemu-system-aarch64"
        )
        #expect(colima?.label == "Colima VM")
    }

    @Test("Unrelated processes and the generic Virtualization VM are not direct matches")
    func nonMatches() {
        #expect(DockerProcessMatcher.directMatch(name: "Safari", executablePath: "/Applications/Safari.app/Contents/MacOS/Safari") == nil)
        #expect(DockerProcessMatcher.directMatch(name: "qemu-system-aarch64", executablePath: "/opt/homebrew/bin/qemu-system-aarch64") == nil)
        let vmPath = "/System/Library/Frameworks/Virtualization.framework/Versions/A/XPCServices/com.apple.Virtualization.VirtualMachine.xpc/Contents/MacOS/com.apple.Virtualization.VirtualMachine"
        #expect(DockerProcessMatcher.directMatch(name: "com.apple.Virtualization.VirtualMachine", executablePath: vmPath) == nil)
        #expect(DockerProcessMatcher.isGenericVirtualizationVM(name: "com.apple.Virtualization.VirtualMachine", executablePath: vmPath))
        // proc_name truncates to 32 characters on macOS; the path must still identify the VM.
        #expect(DockerProcessMatcher.isGenericVirtualizationVM(name: "com.apple.Virtualization.Virtua", executablePath: vmPath))
        #expect(DockerProcessMatcher.isGenericVirtualizationVM(name: "com.apple.Virtualization.Virtua", executablePath: nil))
        #expect(!DockerProcessMatcher.isGenericVirtualizationVM(name: "com.docker.backend", executablePath: "/Applications/Docker.app/Contents/MacOS/com.docker.backend"))
        #expect(!DockerProcessMatcher.isGenericVirtualizationVM(name: "Safari", executablePath: "/Applications/Safari.app/Contents/MacOS/Safari"))
    }

    @Test("Docker children attach to a ranked culprit without changing its totals")
    func childrenAttachment() {
        let base = Fixtures.culprit(id: DockerProcessMatcher.groupID, name: "Docker Desktop VM", cpu: 312, memoryGiB: 6.4)
        let children = [
            CulpritChild(id: "c1", name: "clickhouse", cpuPercent: 280, memoryBytes: 3_100_000_000),
            CulpritChild(id: "c2", name: "temporal", cpuPercent: 22, memoryBytes: 600_000_000),
        ]
        let updated = base.withChildren(children)
        #expect(updated.children == children)
        #expect(updated.id == base.id)
        #expect(updated.cpuPercent == base.cpuPercent)
        #expect(updated.memoryBytes == base.memoryBytes)
    }
}
