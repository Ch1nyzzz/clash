# Clash Shareable Template

This repository is a public-safe Clash template. It does not include real subscription links, node endpoints, or credentials.

## Included Files

- `config.yaml`: shareable template config
- `clash.sh`: helper script for shell proxy env vars and node switching
- `README.md`: usage instructions

## Before You Start

Edit `config.yaml` and replace the example nodes under `proxies:` with your own nodes.

Place your Clash or Mihomo binary in this directory as `./clash`, or adjust the commands below to use your own binary path.

Do not publish any of the following in a public repository:

- subscription URLs
- real `server` addresses
- `uuid`, `password`, `token`, or `secret`

## Start Clash

Foreground:

```bash
cd ~/clash
./clash -d .
```

Background:

```bash
cd ~/clash
nohup ./clash -f config.yaml > clash.log 2>&1 &
```

Using `screen`:

```bash
screen -S clash
cd ~/clash
./clash -d .
# Press Ctrl+A, then D to detach
```

## Set Proxy Env Vars For Current Shell

Enable:

```bash
eval "$(./clash.sh env_on)"
```

Disable:

```bash
eval "$(./clash.sh env_off)"
```

## Inspect And Switch Nodes

List proxy groups:

```bash
./clash.sh list
```

Show current status of the `Proxy` group:

```bash
./clash.sh group Proxy
```

Show available choices in the `Proxy` group:

```bash
./clash.sh choices Proxy
```

Switch to a node:

```bash
./clash.sh select Proxy Example-US
```

## Sharing Advice

- Only share the sanitized template version
- Keep your real nodes in a private local file
- Check `config.yaml` before each push to make sure no real credentials remain
