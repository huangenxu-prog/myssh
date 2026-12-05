#!/bin/bash
set -euo pipefail
dir="$(mktemp -d /tmp/myssh-ssh-ci.XXXXXX)"
port=22222
user="$(id -un)"
cleanup() {
  if [[ -f "$dir/sshd.pid" ]]; then
    sudo -n kill "$(cat "$dir/sshd.pid")" 2>/dev/null || true
  fi
  if [[ -f "$dir/sshd.log" ]]; then sudo -n tail -n 60 "$dir/sshd.log" || true; fi
  rm -rf "$dir"
}
trap cleanup EXIT
ssh-keygen -q -t ed25519 -N '' -f "$dir/client"
ssh-keygen -q -t ed25519 -N '' -f "$dir/host"
cp "$dir/client.pub" "$dir/authorized_keys"
chmod 600 "$dir/authorized_keys"
cat >"$dir/sshd_config" <<EOF
Port $port
ListenAddress 127.0.0.1
HostKey $dir/host
PidFile $dir/sshd.pid
AuthorizedKeysFile $dir/authorized_keys
StrictModes no
PubkeyAuthentication yes
PasswordAuthentication no
KbdInteractiveAuthentication no
UsePAM yes
AllowUsers $user
Subsystem sftp internal-sftp
LogLevel VERBOSE
EOF
sudo -n /usr/sbin/sshd -t -f "$dir/sshd_config"
sudo -n /usr/sbin/sshd -f "$dir/sshd_config" -E "$dir/sshd.log"
for i in {1..20}; do
  if nc -z 127.0.0.1 "$port"; then break; fi
  sleep 1
done
# Check fixture separately, so infrastructure failures cannot masquerade as app failures.
ssh -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$dir/known_hosts" -o BatchMode=yes -o IdentitiesOnly=yes -i "$dir/client" -p "$port" "$user@127.0.0.1" 'printf fixture-ok'
export MYSSH_TEST_KEY="$dir/client" MYSSH_TEST_HOST_KEY="$dir/host.pub"
export MYSSH_TEST_USER="$user" MYSSH_TEST_PORT="$port" MYSSH_TEST_DIR="$dir"
swift run SSHIntegration
