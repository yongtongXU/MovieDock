import Darwin
import Foundation

// One prompt per connection. No password in the environment, argv or files.
guard let path = ProcessInfo.processInfo.environment[SSHChannel.variable],
    CommandLine.arguments.count == 2, CommandLine.arguments[1].utf8.count <= 1024
else { exit(1) }
let fd = SSHChannel.open(path, listener: false)
guard fd >= 0 else { exit(1) }
let channel = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
do {
    try channel.write(contentsOf: Data(CommandLine.arguments[1].utf8))
    shutdown(fd, SHUT_WR)
    guard var answer = try channel.readToEnd(), !answer.isEmpty else { exit(1) }
    answer.append(10)
    try FileHandle.standardOutput.write(contentsOf: answer)
} catch { exit(1) }
