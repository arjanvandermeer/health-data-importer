// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "Probe", products: [.library(name: "Probe", targets: ["Probe"])], targets: [.target(name: "Probe"), .testTarget(name: "ProbeTests", dependencies: ["Probe"])])
