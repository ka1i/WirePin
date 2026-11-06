import Darwin

@main
enum WirePinHelperMain {
    static func main() { exit(HelperRuntime.run(arguments: CommandLine.arguments)) }
}
