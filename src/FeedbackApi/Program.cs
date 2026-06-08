using Microsoft.EntityFrameworkCore;

var builder = WebApplication.CreateBuilder(args);

var connectionString = builder.Configuration.GetConnectionString("DefaultConnection");

if (string.IsNullOrEmpty(connectionString))
    builder.Services.AddDbContext<FeedbackDbContext>(o => o.UseInMemoryDatabase("feedback"));
else
    builder.Services.AddDbContext<FeedbackDbContext>(o => o.UseSqlServer(connectionString));

var appInsightsCs = builder.Configuration["ApplicationInsights:ConnectionString"];
if (!string.IsNullOrEmpty(appInsightsCs))
    builder.Services.AddApplicationInsightsTelemetry();

var app = builder.Build();

using (var scope = app.Services.CreateScope())
    scope.ServiceProvider.GetRequiredService<FeedbackDbContext>().Database.EnsureCreated();

app.MapGet("/health", () => Results.Ok(new { status = "healthy" }));

app.MapGet("/feedback", async (FeedbackDbContext db) =>
    await db.Feedback.OrderByDescending(f => f.SubmittedAt).ToListAsync());

app.MapPost("/feedback", async (FeedbackDbContext db, FeedbackRequest req) =>
{
    if (string.IsNullOrWhiteSpace(req.Message))
        return Results.BadRequest(new { error = "Message is required." });

    if (req.Message.Length > 1000)
        return Results.BadRequest(new { error = "Message must be 1000 characters or fewer." });

    var item = new FeedbackItem
    {
        Id = Guid.NewGuid(),
        Name = req.Name?.Trim(),
        Email = req.Email?.Trim(),
        Message = req.Message.Trim(),
        Rating = req.Rating,
        SubmittedAt = DateTime.UtcNow
    };

    db.Feedback.Add(item);
    await db.SaveChangesAsync();

    return Results.Created($"/feedback/{item.Id}", item);
});

app.MapGet("/feedback/{id:guid}", async (FeedbackDbContext db, Guid id) =>
    await db.Feedback.FindAsync(id) is { } item
        ? Results.Ok(item)
        : Results.NotFound());

app.MapDelete("/feedback/{id:guid}", async (FeedbackDbContext db, Guid id) =>
{
    var item = await db.Feedback.FindAsync(id);
    if (item is null) return Results.NotFound();
    db.Feedback.Remove(item);
    await db.SaveChangesAsync();
    return Results.NoContent();
});

app.Run();

record FeedbackRequest(string? Name, string? Email, string Message, int? Rating);
