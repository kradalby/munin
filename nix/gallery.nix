# A gallery built by a static munin: $out is its content/ tree.
#
# Runs with env -i in the sandbox -- no host libc, no /usr/share, no locale,
# tz database or fontconfig -- which is the portability assertion for the
# static binary. A foreign arch runs under qemu-user, which needs no binfmt
# registration.
{
  pkgs,
  name,
  # A gallery directory: munin.json plus its sourceFolder.
  gallery,
  munin,
  emulator ? null,
}:
pkgs.runCommand "munin-gallery-${name}" {} ''
  cp -r ${gallery} work
  chmod -R u+w work
  rm -rf work/content

  # Munin copies each source's mtime into its photo JSON, and neither git nor
  # the store keeps a meaningful one. Any fixed instant works; changing it
  # changes every generated JSON.
  TZ=UTC find work -exec touch -t 200101010000.00 {} +

  (cd work && env -i ${pkgs.lib.optionalString (emulator != null) emulator} ${munin}/bin/munin)

  # The *_original files are relative links into the source tree. Only here,
  # with it beside content/, can a wrong link depth be seen: $out keeps
  # content/ alone, and the smoke diff compares link text.
  dangling=$(find work/content -xtype l)
  if [ -n "$dangling" ]; then
    echo "FAIL: links that do not resolve:" >&2
    echo "$dangling" >&2
    exit 1
  fi

  mv work/content $out
''
