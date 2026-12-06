{
  lib,
  buildNpmPackage,
  fetchurl,
}:

let
  release = builtins.fromJSON (builtins.readFile ./obsidian-headless-release.json);
in
buildNpmPackage {
  pname = "obsidian-headless";
  inherit (release) version npmDepsHash;

  src = fetchurl {
    url = "https://registry.npmjs.org/obsidian-headless/-/obsidian-headless-${release.version}.tgz";
    hash = release.sourceHash;
  };

  dontNpmBuild = true;

  postPatch = ''
    cp ${./obsidian-headless-package-lock.json} package-lock.json
  '';

  meta = {
    description = "Headless client for Obsidian services";
    homepage = "https://github.com/obsidianmd/obsidian-headless";
    license = lib.licenses.unfree;
    mainProgram = "ob";
    platforms = [
      "x86_64-linux"
      "aarch64-linux"
    ];
  };
}
