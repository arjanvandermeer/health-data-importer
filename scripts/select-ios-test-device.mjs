import { readFileSync } from "node:fs";
import { pathToFileURL } from "node:url";

export function selectIOSTestDevice(inventory, requestedID) {
  const candidates = Object.entries(inventory.devices ?? {}).flatMap(([runtime, devices]) => {
    const version = runtime.match(/\.iOS-(\d+)-(\d+)(?:-(\d+))?$/);
    if (!version || !Array.isArray(devices)) return [];
    return devices.filter(device => device.isAvailable === true && /^iPhone\b/.test(device.name)
      && /^com\.apple\.CoreSimulator\.SimDeviceType\.iPhone-[A-Za-z0-9-]+$/.test(device.deviceTypeIdentifier)
      && /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(device.udid))
      .map(device => ({ ...device, runtime, version: version.slice(1).map(value => Number(value ?? 0)) }));
  });
  if (requestedID) {
    const selected = candidates.find(device => device.udid === requestedID);
    if (!selected) throw new Error("IOS_TEST_TEMPLATE_ID must identify an available iPhone simulator.");
    return selected;
  }
  candidates.sort((a, b) => {
    for (let index = 0; index < 3; index++) {
      if (a.version[index] !== b.version[index]) return b.version[index] - a.version[index];
    }
    return a.name.localeCompare(b.name, "en") || a.udid.localeCompare(b.udid, "en");
  });
  if (!candidates.length) throw new Error("No available iPhone simulator; install an iOS simulator runtime before running the quality gate.");
  return candidates[0];
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  try {
    const selected = selectIOSTestDevice(JSON.parse(readFileSync(0, "utf8")), process.env.IOS_TEST_TEMPLATE_ID);
    console.log(`${selected.runtime}\t${selected.deviceTypeIdentifier}`);
  } catch (error) {
    console.error(error.message);
    process.exitCode = 1;
  }
}
