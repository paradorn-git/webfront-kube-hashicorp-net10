using Webfront.Net10.Configuration;
using Webfront.Net10.Options;
using Webfront.Net10.Services;

var builder = WebApplication.CreateBuilder(args);

builder.AddWebfrontVaultConfiguration();

builder.Services.Configure<VaultOptions>(builder.Configuration.GetSection(VaultOptions.SectionName));
builder.Services.Configure<AppSettingsOptions>(builder.Configuration.GetSection(AppSettingsOptions.SectionName));

builder.Services.AddSingleton<IClientCertificateLoader, ClientCertificateLoader>();
builder.Services.AddSingleton<IVaultDirectMtlsClient, VaultDirectMtlsClient>();
builder.Services.AddSingleton<IVaultKubernetesAuthClient, VaultKubernetesAuthClient>();
builder.Services.AddSingleton<IVaultAgentFileInspector, VaultAgentFileInspector>();
builder.Services.AddScoped<IVaultStatusService, VaultStatusService>();

builder.Services.AddRazorPages();

var app = builder.Build();

if (!app.Environment.IsDevelopment())
{
    app.UseExceptionHandler("/Error");
    app.UseHsts();
}

app.UseRouting();
app.UseAuthorization();

app.MapStaticAssets();
app.MapRazorPages().WithStaticAssets();

app.MapGet("/api/status", (IVaultStatusService statusService) => Results.Ok(statusService.GetSnapshot()));

app.Run();

public partial class Program
{
}
