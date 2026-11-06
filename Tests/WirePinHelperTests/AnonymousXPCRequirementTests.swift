import Foundation
import Security
import XCTest
import WirePinCore
@testable import WirePinHelper

/// Local adapter evidence only: a signed process uses an anonymous listener, never Mach/root.
final class AnonymousXPCRequirementTests: XCTestCase {
    func testClientRejectsUnexpectedHelperWithTheSameSigningIdentifier() throws {
        let helper = try AnonymousSignedFixture(signingIdentifier: "com.ixayda.WirePin.helper")
        let other = try AnonymousSignedFixture(variant: 2, signingIdentifier: "com.ixayda.WirePin.helper")
        let identity = try ExactCodeIdentity(signingIdentifier: "com.ixayda.WirePin.helper", cdhash: helper.cdhash)
        let requirement = try identity.requirementString()
        let allowed = try helper.probe(requirement: requirement, direction: "client")
        XCTAssertEqual(allowed.status, 0, allowed.output)
        XCTAssertEqual(allowed.output, "replies=1\n")
        let denied = try other.probe(requirement: requirement, direction: "client")
        XCTAssertEqual(denied.status, 20, denied.output)
        XCTAssertEqual(denied.output, "replies=0\n")
    }

    func testExactRequirementAllowsMatchingProcessAndRejectsSameIdentifierDifferentCDHash() throws {
        let fixture = try AnonymousSignedFixture()
        let other = try AnonymousSignedFixture(variant: 2)
        let binding = try HelperTrustBinding.decode(from: bindingJSON {
            $0["app"] = ["signingIdentifier": "com.ixayda.WirePin", "cdhash": fixture.cdhash]
        })
        XCTAssertNotEqual(fixture.cdhash, other.cdhash)
        let requirement = try binding.app.requirementString()
        let allowed = try fixture.probe(requirement: requirement)
        XCTAssertEqual(allowed.status, 0, allowed.output)
        XCTAssertEqual(allowed.output, "replies=1\n")
        let denied = try other.probe(requirement: requirement)
        XCTAssertEqual(denied.status, 20, denied.output)
        XCTAssertEqual(denied.output, "replies=0\n")
    }
}

private final class AnonymousSignedFixture {
    let directory: URL
    let executable: URL
    let cdhash: String

    init(variant: Int = 1, signingIdentifier: String = "com.ixayda.WirePin") throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        executable = directory.appendingPathComponent("anonymous-xpc")
        let source = directory.appendingPathComponent("fixture.m")
        try Self.source.write(to: source, atomically: true, encoding: .utf8)
        let compiled = try Self.run("/usr/bin/xcrun", ["clang", "-fobjc-arc", "-fblocks", "-framework", "Foundation", "-DVARIANT=\(variant)", source.path, "-o", executable.path])
        guard compiled.status == 0 else { throw FixtureError.tool(compiled.output) }
        let signed = try Self.run("/usr/bin/codesign", ["--force", "--sign", "-", "--options", "runtime", "--identifier", signingIdentifier, executable.path])
        guard signed.status == 0 else { throw FixtureError.tool(signed.output) }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(executable as CFURL, SecCSFlags(), &code) == errSecSuccess, let code else { throw FixtureError.identity }
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let fields = information as? [String: Any], let hash = fields[kSecCodeInfoUnique as String] as? Data else { throw FixtureError.identity }
        cdhash = hash.map { String(format: "%02x", $0) }.joined()
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
    func probe(requirement: String, direction: String = "server") throws -> (status: Int32, output: String) {
        try Self.run(executable.path, [requirement, direction])
    }
    private static func run(_ executable: String, _ arguments: [String]) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
    private enum FixtureError: Error { case tool(String), identity }
    private static let source = #"""
    #import <Foundation/Foundation.h>
    @protocol Probe
    - (void)health:(NSData *)request withReply:(void (^)(NSData *))reply;
    @end
    @interface Server : NSObject <Probe, NSXPCListenerDelegate>
    @property NSString *requirement;
    @end
    @implementation Server
    - (void)health:(NSData *)request withReply:(void (^)(NSData *))reply { reply(request); }
    - (BOOL)listener:(NSXPCListener *)listener shouldAcceptNewConnection:(NSXPCConnection *)connection {
        if (self.requirement) [connection setCodeSigningRequirement:self.requirement];
        connection.exportedInterface = [NSXPCInterface interfaceWithProtocol:@protocol(Probe)];
        connection.exportedObject = self;
        [connection activate];
        return YES;
    }
    @end
    int main(int argc, const char **argv) { @autoreleasepool {
        static volatile int variant = VARIANT;
        if (argc != 3 || variant < 1) return 99;
        BOOL checkServer = strcmp(argv[2], "client") == 0;
        NSString *requirement = [NSString stringWithUTF8String:argv[1]];
        Server *server = [Server new];
        server.requirement = checkServer ? nil : requirement;
        NSXPCListener *listener = [NSXPCListener anonymousListener];
        if (server.requirement) [listener setConnectionCodeSigningRequirement:server.requirement];
        listener.delegate = server;
        [listener activate];
        NSXPCConnection *client = [[NSXPCConnection alloc] initWithListenerEndpoint:listener.endpoint];
        if (checkServer) [client setCodeSigningRequirement:requirement];
        client.remoteObjectInterface = [NSXPCInterface interfaceWithProtocol:@protocol(Probe)];
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        NSLock *lock = [NSLock new];
        __block int replies = 0;
        [client activate];
        id<Probe> proxy = [client remoteObjectProxyWithErrorHandler:^(NSError *error) { dispatch_semaphore_signal(done); }];
        [proxy health:[NSData data] withReply:^(NSData *data) { [lock lock]; replies++; [lock unlock]; dispatch_semaphore_signal(done); }];
        long timeout = dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
        [client invalidate];
        [listener invalidate];
        [lock lock]; int count = replies; [lock unlock];
        printf("replies=%d\n", count);
        return timeout ? 21 : (count == 1 ? 0 : 20);
    } }
    """#
}
