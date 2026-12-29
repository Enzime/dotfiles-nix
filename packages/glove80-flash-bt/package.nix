{
  python3Packages,
  firmware,
}:
python3Packages.buildPythonApplication {
  pname = "glove80-flash-bt";
  version = "0";
  pyproject = false;

  src = ./.;

  postPatch = ''
    substituteInPlace glove80_flash_bt.py --replace-fail @firmware@ ${firmware}
  '';

  dependencies = [
    python3Packages.hidapi
    python3Packages.nrf-ota
  ];

  installPhase = ''
    runHook preInstall
    install -Dm755 glove80_flash_bt.py $out/bin/glove80-flash-bt
    runHook postInstall
  '';

  # Without the keyboard, with HID and Bluetooth faked
  nativeCheckInputs = [
    python3Packages.flake8
    python3Packages.pytestCheckHook
  ];
  preCheck = ''
    flake8 --ignore E501 .
  '';
}
