using Microsoft.EntityFrameworkCore;

public class FeedbackDbContext(DbContextOptions<FeedbackDbContext> options) : DbContext(options)
{
    public DbSet<FeedbackItem> Feedback => Set<FeedbackItem>();
}

public class FeedbackItem
{
    public Guid Id { get; set; }
    public string? Name { get; set; }
    public string? Email { get; set; }
    public required string Message { get; set; }
    public int? Rating { get; set; }
    public DateTime SubmittedAt { get; set; }
}
