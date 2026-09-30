//
//  main.swift
//  HeadlessCLI
//

// The one source file with a branch outside the gate: a release build without the HeadlessHost
// trait still links this executable, and it must say why it does nothing rather than exit quietly.
#if DEBUG || HeadlessHost
#if os(macOS)

print("headless: not implemented yet")

#endif
#else

import Foundation

FileHandle.standardError.write(Data("headless: build with --traits HeadlessHost (or in debug); release builds without the trait contain no kit code\n".utf8))
exit(1)

#endif
