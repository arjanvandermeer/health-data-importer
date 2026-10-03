import assert from "node:assert/strict";
import test from "node:test";
import { selectIOSTestDevice } from "./select-ios-test-device.mjs";

const id = digit => `${digit.repeat(8)}-${digit.repeat(4)}-${digit.repeat(4)}-${digit.repeat(4)}-${digit.repeat(12)}`;
const phone = (name, digit, isAvailable = true) => ({ name, udid: id(digit), isAvailable, deviceTypeIdentifier: "com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro" });
const inventory = { devices: {
  "com.apple.CoreSimulator.SimRuntime.iOS-18-5": [phone("iPhone 16", "1")],
  "com.apple.CoreSimulator.SimRuntime.iOS-26-0": [phone("iPhone 17 Pro", "3"), phone("iPhone 17", "2"), phone("iPhone 17", "4", false)],
  "com.apple.CoreSimulator.SimRuntime.tvOS-27-0": [phone("iPhone misleading", "5")],
  "com.apple.CoreSimulator.SimRuntime.iOS-27-0": [phone("iPad Pro", "6")],
} };

test("selects the newest available iOS runtime and a stable iPhone independent of inventory order", () => {
  assert.equal(selectIOSTestDevice(inventory).udid, id("2"));
  const reversed = { devices: Object.fromEntries(Object.entries(inventory.devices).reverse().map(([key, value]) => [key, [...value].reverse()])) };
  assert.equal(selectIOSTestDevice(reversed).udid, id("2"));
});

test("accepts an explicit available iPhone and rejects unavailable or foreign devices", () => {
  assert.equal(selectIOSTestDevice(inventory, id("1")).udid, id("1"));
  for (const requested of [id("4"), id("5"), id("6"), "invalid"]) {
    assert.throws(() => selectIOSTestDevice(inventory, requested), /available iPhone/);
  }
});

test("missing iOS runtimes fail instead of silently falling back to build-only validation", () => {
  assert.throws(() => selectIOSTestDevice({ devices: {} }), /No available iPhone/);
});
