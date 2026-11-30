using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace QuickWords;

public sealed record ApiConfig(string BaseUrl = "https://api.deepseek.com", string Model = "deepseek-flash")
{
    public Uri Endpoint
    {
        get
        {
            if (!Uri.TryCreate(BaseUrl.Trim().TrimEnd('/'), UriKind.Absolute, out var uri) || uri.Scheme != "https" || uri.UserInfo.Length > 0 || uri.Query.Length > 0 || uri.Fragment.Length > 0 || string.IsNullOrEmpty(uri.Host)) throw new ArgumentException("请求地址必须是 HTTPS 地址，不含密钥、查询参数或账号密码。");
            if (uri.AbsolutePath.TrimEnd('/').EndsWith("/chat/completions", StringComparison.OrdinalIgnoreCase)) throw new ArgumentException("请填写 Base URL，不要包含 /chat/completions。");
            return uri;
        }
    }
    public string CredentialTarget => "QuickWords/API/" + Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(Endpoint.AbsoluteUri.TrimEnd('/'))));
    public void Validate() { _ = Endpoint; if (string.IsNullOrWhiteSpace(Model) || Model.Length > 160) throw new ArgumentException("请填写有效的模型名称。"); }
}
public sealed class SettingsStore
{
    private readonly string path;
    public ApiConfig Current { get; private set; }
    public string? RecoveryMessage { get; private set; }
    public SettingsStore(string folder)
    {
        path = Path.Combine(folder, "settings.json");
        try
        {
            Current = File.Exists(path) ? JsonSerializer.Deserialize<ApiConfig>(File.ReadAllText(path), JsonFiles.Options) ?? new() : new();
            Current.Validate();
        }
        catch
        {
            Current = new();
            try { if (File.Exists(path)) File.Copy(path, path + ".unreadable-" + DateTime.UtcNow.Ticks); } catch { }
            RecoveryMessage = "AI 设置无法读取，已使用默认配置。原设置文件保留，离线词本仍可正常使用。";
        }
    }
    public void Save(ApiConfig config)
    {
        config.Validate(); NotebookStore.AtomicWrite(path, JsonSerializer.SerializeToUtf8Bytes(config, JsonFiles.Options)); Current = config;
    }
}
public static class Credentials
{
    private const int Generic = 1;
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)] private struct Credential
    {
        public int Flags, Type;
        public string TargetName, Comment;
        public long LastWritten;
        public int CredentialBlobSize;
        public IntPtr CredentialBlob;
        public int Persist, AttributeCount;
        public IntPtr Attributes;
        public string? TargetAlias, UserName;
    }
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)] private static extern bool CredRead(string target, int type, int flags, out IntPtr credential);
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)] private static extern bool CredWrite(ref Credential credential, int flags);
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)] private static extern bool CredDelete(string target, int type, int flags);
    [DllImport("advapi32.dll")] private static extern void CredFree(IntPtr buffer);
    public static string? Read(ApiConfig config)
    {
        if (!CredRead(config.CredentialTarget, Generic, 0, out var pointer))
        {
            if (Marshal.GetLastWin32Error() == 1168) return null;
            throw new IOException("无法读取 Windows 凭据管理器中的密钥。");
        }
        try
        {
            var credential = Marshal.PtrToStructure<Credential>(pointer);
            if (credential.CredentialBlobSize is <= 0 or > 5120) throw new IOException("保存的密钥格式异常。");
            var bytes = new byte[credential.CredentialBlobSize]; Marshal.Copy(credential.CredentialBlob, bytes, 0, bytes.Length);
            try { return Encoding.UTF8.GetString(bytes); } finally { CryptographicOperations.ZeroMemory(bytes); }
        }
        finally { CredFree(pointer); }
    }
    public static void Save(ApiConfig config, string secret)
    {
        secret = secret.Trim();
        if (secret.Length is < 8 or > 2048 || secret.Contains('\n') || secret.Contains('\r')) throw new ArgumentException("密钥格式不正确。");
        var bytes = Encoding.UTF8.GetBytes(secret); var blob = Marshal.AllocHGlobal(bytes.Length);
        try
        {
            Marshal.Copy(bytes, 0, blob, bytes.Length);
            var credential = new Credential { Type = Generic, TargetName = config.CredentialTarget, Comment = "Quick Words API key", CredentialBlob = blob, CredentialBlobSize = bytes.Length, Persist = 2, UserName = config.Endpoint.Host };
            if (!CredWrite(ref credential, 0)) throw new IOException("无法把密钥保存到 Windows 凭据管理器。");
        }
        finally { for (var i = 0; i < bytes.Length; i++) Marshal.WriteByte(blob, i, 0); Marshal.FreeHGlobal(blob); CryptographicOperations.ZeroMemory(bytes); }
    }
    public static void Delete(ApiConfig config)
    {
        if (!CredDelete(config.CredentialTarget, Generic, 0) && Marshal.GetLastWin32Error() != 1168) throw new IOException("未能删除该服务的密钥。");
    }
}
