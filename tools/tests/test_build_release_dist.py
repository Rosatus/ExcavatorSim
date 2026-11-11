"""Exercise release orchestration with native builders replaced by local fixtures."""

from __future__ import annotations

import os
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
SCRIPT = REPO_ROOT / "tools" / "build_release_dist.ps1"

HARNESS = r"""
$ErrorActionPreference = 'Stop'
$GodotExe = ''
$ToolchainRoot = ''
$IncludeConstructionMap = $false
$IncludeUrbanMap = $false
function Assert-NoRunningReleaseProcesses {}
function Move-Item {
    param([string]$LiteralPath, [string]$Destination)
    $archivePattern = '*.release-staging-*/ExcavatorSim-linux-x86_64.tar.gz'
    if ($env:FAIL_INSTALL -eq '1' -and
        $LiteralPath.Replace('\', '/') -like $archivePattern) {
        throw 'injected archive install failure'
    }
    Microsoft.PowerShell.Management\Move-Item -LiteralPath $LiteralPath -Destination $Destination
}
function wsl.exe {
    $global:LASTEXITCODE = 0
    if ($args[0] -ne 'wslpath') { throw 'Unexpected direct WSL invocation' }
    return $args[-1].Replace('\', '/')
}
function Write-FixtureFile([string]$Path, [string]$Content) {
    New-Item -ItemType Directory -Path (Split-Path -Parent $Path) -Force | Out-Null
    [IO.File]::WriteAllText($Path, $Content)
}
function Write-Gateway([string]$Path, [bool]$Linux) {
    $binary = if ($Linux) { 'gateway' } else { 'gateway.exe' }
    Write-FixtureFile (Join-Path $Path $binary) 'new gateway'
    foreach ($model in @('sy135', 'sy80u', 'sy155w')) {
        Write-FixtureFile (Join-Path $Path "config/calibration_$model.toml") 'new calibration'
    }
    if ($Linux) {
        foreach ($name in @('can0-setup-helper', 'install_can0_helper.sh',
                           'uninstall_can0_helper.sh')) {
            Write-FixtureFile (Join-Path $Path $name) 'new helper'
        }
    }
}
function Invoke-NativeChecked {
    param([string]$FilePath, [string[]]$Arguments, [string]$Name)
    switch ($Name) {
        'Windows Gateway build' {
            $index = [Array]::IndexOf($Arguments, '--dist-dir')
            $path = Join-Path $repoRoot 'dist/can_gateway'
            if ($index -ge 0) { $path = $Arguments[$index + 1] }
            Write-Gateway $path $false
        }
        'Linux Gateway build' {
            $path = Join-Path $godotDist 'linux/can_gateway'
            if ($Arguments[-1] -match "--dist-dir '([^']+)'") { $path = $Matches[1] }
            Write-Gateway $path $true
        }
        'Godot Windows export' {
            if ($env:FAIL_EXPORT -eq '1') { throw 'injected Windows export failure' }
            Write-FixtureFile $Arguments[-1] 'new Windows game'
            $library = 'addons/terrain_3d/bin/libterrain.windows.release.x86_64.dll'
            Copy-Item (Join-Path $godotProject $library) (Split-Path -Parent $Arguments[-1])
        }
        'Godot Linux export' {
            Write-FixtureFile $Arguments[-1] 'new Linux game'
            $library = 'addons/terrain_3d/bin/libterrain.linux.release.x86_64.so'
            Copy-Item (Join-Path $godotProject $library) (Split-Path -Parent $Arguments[-1])
        }
        'Linux release archive' { Write-FixtureFile $Arguments[-1] 'new archive' }
        { $_ -like 'manifest *' } {
            $index = [Array]::IndexOf($Arguments, '--output')
            Write-FixtureFile $Arguments[$index + 1] '{"fixture":"new manifest"}'
        }
        { $_ -in @('model source asset provenance', 'isolated Godot import',
            'source Voxel module canary',
            'Windows Voxel template canary export', 'Linux Voxel template canary export',
            'Windows packaged Voxel module canary', 'Linux packaged Voxel module canary') } {}
        default { throw "Unexpected native command: $Name" }
    }
}
$ast = [Management.Automation.Language.Parser]::ParseFile(
    $env:RELEASE_SCRIPT, [ref]$null, [ref]$null)
$statements = foreach ($statement in $ast.EndBlock.Statements) {
    if ($statement -is [Management.Automation.Language.FunctionDefinitionAst] -and
        $statement.Name -in @('Invoke-NativeChecked', 'Assert-NoRunningReleaseProcesses')) {
        continue
    }
    $statement.Extent.Text
}
# Execute the real orchestration/functions with only native process boundaries stubbed.
$fixtureScript = Join-Path $PSScriptRoot 'invoke-release.ps1'
[IO.File]::WriteAllText($fixtureScript, ($statements -join "`n"))
. $fixtureScript
"""

TOOLCHAIN = r"""
function New-GodotVoxelExportProject {
    param([string]$Source, [string]$Destination, [string]$GodotExe, [string]$ToolchainRoot)
    New-Item -ItemType Directory -Path $Destination -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $Destination 'project.godot'), 'run/main_scene="res://scenes/main.tscn"')
    return @{ components = @{ windows_editor = @{ path = 'fixture-editor' } } }
}
"""


def snapshot(root: Path) -> dict[str, bytes]:
    return {
        str(path.relative_to(root)): path.read_bytes() for path in root.rglob("*") if path.is_file()
    }


class BuildReleaseStagingTest(unittest.TestCase):
    def _run_build(
        self, root: Path, *, fail_export: bool, fail_install: bool = False
    ) -> subprocess.CompletedProcess[str]:
        tools = root / "tools"
        tools.mkdir()
        (tools / "harness.ps1").write_text(HARNESS, encoding="utf-8")
        (tools / "godot_voxel_toolchain.ps1").write_text(TOOLCHAIN, encoding="utf-8")
        for relative in (
            "LICENSE",
            "NOTICE.md",
            "assets/licenses/VoxelTools-LICENSE.txt",
            "assets/licenses/VoxelTools-PROVENANCE.md",
            "godot/client/addons/terrain_3d/LICENSE.txt",
            "godot/client/addons/sky_3d/LICENSE.txt",
            "godot/client/addons/sky_3d/EXCAVATORSIM-PROVENANCE.md",
            "godot/client/addons/terrain_3d/bin/libterrain.windows.release.x86_64.dll",
            "godot/client/addons/terrain_3d/bin/libterrain.linux.release.x86_64.so",
        ):
            path = root / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("fixture source", encoding="utf-8")
        return subprocess.run(
            ["pwsh", "-NoProfile", "-NonInteractive", "-File", str(tools / "harness.ps1")],
            cwd=root,
            env=dict(
                os.environ,
                RELEASE_SCRIPT=str(SCRIPT),
                FAIL_EXPORT="1" if fail_export else "0",
                FAIL_INSTALL="1" if fail_install else "0",
            ),
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            check=False,
            timeout=30,
        )

    def _old_release(self, root: Path) -> None:
        for relative in (
            "dist/can_gateway/gateway.exe",
            "godot/dist/windows/ExcavatorSim.exe",
            "godot/dist/windows/can_gateway/gateway.exe",
            "godot/dist/linux/ExcavatorSim.x86_64",
            "godot/dist/linux/can_gateway/gateway",
            "godot/dist/ExcavatorSim-linux-x86_64.tar.gz",
            "godot/dist/linux/can_gateway/config/calibration_sy135.toml",
            "godot/dist/linux/build-manifest.json",
            "godot/dist/linux/can_gateway/build-manifest.json",
            "godot/dist/windows/can_gateway/output/recording.csv",
            "godot/dist/linux/can_gateway/output/recording.csv",
        ):
            path = root / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("old " + relative, encoding="utf-8")

    def test_export_failure_preserves_every_existing_release_byte(self) -> None:
        with tempfile.TemporaryDirectory(prefix="release-staging-") as directory:
            root = Path(directory)
            self._old_release(root)
            before = snapshot(root)
            result = self._run_build(root, fail_export=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("injected Windows export failure", result.stderr)
            for relative, content in before.items():
                self.assertEqual((root / relative).read_bytes(), content, relative)
            self.assertFalse(list((root / "godot/dist").glob(".release-*")))

    def test_success_installs_both_games_gateways_and_archive(self) -> None:
        with tempfile.TemporaryDirectory(prefix="release-staging-") as directory:
            root = Path(directory)
            self._old_release(root)
            result = self._run_build(root, fail_export=False)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            for relative in (
                "windows/ExcavatorSim.exe",
                "linux/ExcavatorSim.x86_64",
                "windows/can_gateway/gateway.exe",
                "linux/can_gateway/gateway",
                "ExcavatorSim-linux-x86_64.tar.gz",
            ):
                self.assertTrue(
                    (root / "godot/dist" / relative).read_text().startswith("new"), relative
                )
            self.assertEqual(
                (root / "dist/can_gateway/gateway.exe").read_text(),
                "old dist/can_gateway/gateway.exe",
            )
            recordings = list((root / "output/release-build-residue").rglob("recording.csv"))
            self.assertEqual(
                {path.read_text() for path in recordings},
                {
                    "old godot/dist/windows/can_gateway/output/recording.csv",
                    "old godot/dist/linux/can_gateway/output/recording.csv",
                },
            )
            self.assertFalse(list((root / "godot/dist").glob(".release-*")))

    def test_install_failure_restores_all_old_artifacts_and_recordings(self) -> None:
        with tempfile.TemporaryDirectory(prefix="release-staging-") as directory:
            root = Path(directory)
            self._old_release(root)
            before = snapshot(root)
            result = self._run_build(root, fail_export=False, fail_install=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("injected archive install failure", result.stderr)
            for relative, content in before.items():
                self.assertEqual((root / relative).read_bytes(), content, relative)
            self.assertFalse(list((root / "godot/dist").glob(".release-*")))


if __name__ == "__main__":
    unittest.main()
