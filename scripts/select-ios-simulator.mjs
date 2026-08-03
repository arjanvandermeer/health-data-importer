let input = "";
for await (const chunk of process.stdin) {
  input += chunk;
}

const simulatorData = JSON.parse(input);
const availableIPhones = Object.values(simulatorData.devices ?? {})
  .flat()
  .filter(device => device.isAvailable && device.name.startsWith("iPhone"));

const selected = availableIPhones.find(device => device.state === "Booted") ?? availableIPhones[0];
if (!selected) {
  console.error("No available iPhone simulator was found.");
  process.exit(1);
}

process.stdout.write(selected.udid);
