<#
.SYNOPSIS
  Lists the active audio endpoints and changes the default playback device, for
  the Windows audio device watch proof. No elevation: the default device is a
  per-user setting (IPolicyConfig). Restore the original default afterwards.

.EXAMPLE
  pwsh tool/windows-default-audio-device.ps1 list
  pwsh tool/windows-default-audio-device.ps1 set "Speakers"
  pwsh tool/windows-default-audio-device.ps1 storm 120 130   # alternate every 120 ms, 130 times
#>
param(
  [Parameter(Mandatory, Position = 0)][ValidateSet('list', 'set', 'storm')][string]$Action,
  [Parameter(Position = 1)][string]$Argument1,
  [Parameter(Position = 2)][int]$Argument2
)

Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;

public static class FacAudioDevices {
  [ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface IMMDeviceEnumerator {
    [PreserveSig] int EnumAudioEndpoints(int dataFlow, int stateMask, out IMMDeviceCollection devices);
    [PreserveSig] int GetDefaultAudioEndpoint(int dataFlow, int role, out IMMDevice endpoint);
  }
  [ComImport, Guid("0BD7A1BE-7A1A-44DB-8397-CC5392387B5E"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface IMMDeviceCollection {
    [PreserveSig] int GetCount(out uint count);
    [PreserveSig] int Item(uint i, out IMMDevice device);
  }
  [ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface IMMDevice {
    [PreserveSig] int Activate(ref Guid iid, int ctx, IntPtr p, [MarshalAs(UnmanagedType.IUnknown)] out object o);
    [PreserveSig] int OpenPropertyStore(int access, out IPropertyStore store);
    [PreserveSig] int GetId([MarshalAs(UnmanagedType.LPWStr)] out string id);
  }
  [ComImport, Guid("886d8eeb-8cf2-4446-8d02-cdba1dbdcf99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface IPropertyStore {
    [PreserveSig] int GetCount(out uint c);
    [PreserveSig] int GetAt(uint i, out PropertyKey k);
    [PreserveSig] int GetValue(ref PropertyKey k, out PropVariant v);
  }
  [ComImport, Guid("f8679f50-850a-41cf-9c72-430f290290c8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface IPolicyConfig {
    [PreserveSig] int GetMixFormat(string d, IntPtr f);
    [PreserveSig] int GetDeviceFormat(string d, int def, IntPtr f);
    [PreserveSig] int ResetDeviceFormat(string d);
    [PreserveSig] int SetDeviceFormat(string d, IntPtr a, IntPtr b);
    [PreserveSig] int GetProcessingPeriod(string d, int def, IntPtr a, IntPtr b);
    [PreserveSig] int SetProcessingPeriod(string d, IntPtr a);
    [PreserveSig] int GetShareMode(string d, IntPtr m);
    [PreserveSig] int SetShareMode(string d, IntPtr m);
    [PreserveSig] int GetPropertyValue(string d, int fx, ref PropertyKey k, IntPtr v);
    [PreserveSig] int SetPropertyValue(string d, int fx, ref PropertyKey k, IntPtr v);
    [PreserveSig] int SetDefaultEndpoint([MarshalAs(UnmanagedType.LPWStr)] string d, int role);
    [PreserveSig] int SetEndpointVisibility(string d, int visible);
  }
  [StructLayout(LayoutKind.Sequential, Pack = 4)] struct PropertyKey { public Guid fmtid; public uint pid; }
  [StructLayout(LayoutKind.Explicit)] struct PropVariant {
    [FieldOffset(0)] public ushort vt; [FieldOffset(8)] public IntPtr pwszVal;
  }

  public class Endpoint { public string Id; public string Name; public bool Render; public bool IsDefault; }

  static IMMDeviceEnumerator Enumerator() {
    return (IMMDeviceEnumerator)Activator.CreateInstance(
      Type.GetTypeFromCLSID(new Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")));
  }

  // Active render and capture endpoints; IsDefault marks the default console device of each flow.
  public static List<Endpoint> List() {
    var enumerator = Enumerator();
    var items = new List<Endpoint>();
    foreach (var flow in new[] { 0, 1 }) {
      string defaultId = null;
      IMMDevice def;
      if (enumerator.GetDefaultAudioEndpoint(flow, 0, out def) == 0) def.GetId(out defaultId);
      IMMDeviceCollection collection;
      enumerator.EnumAudioEndpoints(flow, 1, out collection);
      uint count; collection.GetCount(out count);
      for (uint i = 0; i < count; i++) {
        IMMDevice device; collection.Item(i, out device);
        string id; device.GetId(out id);
        IPropertyStore store; device.OpenPropertyStore(0, out store);
        var key = new PropertyKey { fmtid = new Guid("a45c254e-df1c-4efd-8020-67d146a850e0"), pid = 14 };
        PropVariant value; store.GetValue(ref key, out value);
        items.Add(new Endpoint {
          Id = id, Name = Marshal.PtrToStringUni(value.pwszVal), Render = flow == 0, IsDefault = id == defaultId });
      }
    }
    return items;
  }

  // The default playback device, for every role (console, multimedia, communications).
  public static void SetDefaultRender(string id) {
    var policy = (IPolicyConfig)Activator.CreateInstance(
      Type.GetTypeFromCLSID(new Guid("870af99c-171d-4f9e-af0d-e63df40c2bc9")));
    foreach (var role in new[] { 0, 1, 2 }) policy.SetDefaultEndpoint(id, role);
  }
}
'@

$endpoints = [FacAudioDevices]::List()
function Show-Endpoints {
  foreach ($e in $endpoints) {
    '{0} {1} {2}' -f $(if ($e.Render) { 'render ' } else { 'capture' }), $(if ($e.IsDefault) { '*DEFAULT*' } else { '         ' }), $e.Name
  }
}

switch ($Action) {
  'list' { Show-Endpoints }
  'set' {
    $target = $endpoints | Where-Object { $_.Render -and $_.Name -like "*$Argument1*" } | Select-Object -First 1
    if (-not $target) { throw "No active render endpoint matches '$Argument1'." }
    [FacAudioDevices]::SetDefaultRender($target.Id)
    "default playback device set to: $($target.Name)"
  }
  'storm' {
    $renders = @($endpoints | Where-Object { $_.Render })
    $original = $renders | Where-Object { $_.IsDefault } | Select-Object -First 1
    try {
      for ($i = 0; $i -lt $Argument2; $i++) {
        [FacAudioDevices]::SetDefaultRender($renders[$i % $renders.Count].Id)
        Start-Sleep -Milliseconds ([int]$Argument1)
      }
    }
    finally {
      # The host's default playback device is the one it had before the storm.
      if ($original) { [FacAudioDevices]::SetDefaultRender($original.Id) }
    }
    'storm done; the original default is restored'
  }
}
