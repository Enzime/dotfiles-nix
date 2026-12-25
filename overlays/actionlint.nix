self: super: {
  actionlint = super.actionlint.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [
      # Drop this once it's in a release
      # https://github.com/rhysd/actionlint/pull/654
      (super.fetchpatch {
        name = "support-queue-in-concurrency.patch";
        url = "https://github.com/rhysd/actionlint/commit/644076a59742c2d1540ebd4686eab3c308f0e562.patch";
        hash = "sha256-Lpd7CTkLbzgvAZV2H8G4GTUoPNDCK7PiW3A40+cquUk=";
      })
    ];
  });
}
