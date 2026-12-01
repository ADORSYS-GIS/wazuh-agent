# Company Root CA Runbook

How to install, check and repair the Company Root CA on a laptop.

## What it is for

When the DNS filter blocks a website, the browser is sent to the company block page. The block page presents a certificate signed by the Company Root CA (`CN=root-ca, O=Company`). A laptop that trusts this CA shows the block page. A laptop that does not trust it shows a browser warning such as `NET::ERR_CERT_AUTHORITY_INVALID` instead.

The agent installer installs the CA as one of its steps. This runbook is for laptops where that step did not complete.

## Install or repair

Run one command. It is safe to run again: it does nothing when the CA is already installed and trusted.

| OS      | Command                                                                                                         |
| :------ | :-------------------------------------------------------------------------------------------------------------- |
| macOS   | `curl -fsSL https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-agent/main/scripts/macos/ca-install.sh \| sudo bash` |
| Linux   | `curl -fsSL https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-agent/main/scripts/linux/ca-install.sh \| sudo bash` |
| Windows | `irm https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-agent/main/scripts/windows/ca-install.ps1 \| iex`           |

On Windows, run the command in PowerShell opened with "Run as administrator".

On macOS, run the command in the Terminal app on the laptop itself, not over SSH. Two prompts appear:

1. The terminal asks for your password (`sudo`).
2. macOS shows a dialog that asks for your password or Touch ID to change the certificate trust settings. Confirm it.

The second prompt cannot be skipped. macOS only accepts a new trusted root after the person at the screen confirms it.

After the command finishes, quit the browser completely and open it again.

## Check

Open a blocked site, for example `https://web.whatsapp.com`. The company block page appears without a certificate warning.

On macOS you can also check from the terminal. This prints `Cert N: root-ca` when the CA is trusted and nothing when it is not:

```bash
security dump-trust-settings -d | grep root-ca
```

The Wazuh dashboard shows the same result per laptop in the endpoint baseline check "Ensure the Company Root CA is installed and trusted".

## Known failure: CA installed but not trusted (macOS)

Symptom: the certificate `root-ca` is listed in Keychain Access under System, the browser still shows a certificate warning on blocked sites, and the check above prints nothing.

Cause: an earlier run stored the certificate but could not set trust, because macOS had no screen session to show its confirmation dialog on (background process, SSH, or a dismissed dialog). Installer versions up to v1.8.3 then reported the CA as installed on every later run, because they only looked for the certificate and not for its trust.

Fix: run the macOS command from "Install or repair" and confirm the dialog. The script now detects this state and repairs it.
