{
  lib,
  buildNpmPackage,
  fetchurl,
  makeWrapper,
  nodejs,
  python3,
}:

let
  release = builtins.fromJSON (builtins.readFile ./pi-agent-release.json);
in
buildNpmPackage {
  pname = "pi-coding-agent";
  inherit (release) version npmDepsHash;

  src = fetchurl {
    url = "https://registry.npmjs.org/@earendil-works/pi-coding-agent/-/pi-coding-agent-${release.version}.tgz";
    hash = release.sourceHash;
  };
  dontNpmBuild = true;
  npmFlags = [
    "--omit=dev"
    "--ignore-scripts"
  ];
  nativeBuildInputs = [
    makeWrapper
    python3
  ];

  postPatch = ''
    ${lib.getExe python3} ${../scripts/pi_package.py} strip-dev-dependencies package.json
    ${lib.getExe python3} ${../scripts/pi_package.py} check-lock ${./pi-agent-npm-shrinkwrap.json} ${lib.escapeShellArg release.version}
    cp ${./pi-agent-npm-shrinkwrap.json} npm-shrinkwrap.json
  '';

  preInstall = ''
    python3 ${../scripts/patch_pi_compaction.py} dist/core/agent-session.js dist/bundle
  '';

  postFixup = ''
    wrapProgram $out/bin/pi --prefix PATH : "${lib.makeBinPath [ nodejs ]}"
  '';

  meta = {
    description = "Minimal terminal coding harness";
    homepage = "https://pi.dev";
    license = lib.licenses.mit;
    mainProgram = "pi";
  };
}
