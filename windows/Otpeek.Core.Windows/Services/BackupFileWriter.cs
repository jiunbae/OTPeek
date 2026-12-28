namespace Otpeek.Core.Windows.Services;

/// <summary>Saves an exported backup without risking the one it replaces.</summary>
public static class BackupFileWriter
{
    /// <summary>
    /// Writes a complete copy next to <paramref name="path"/> and then switches to it. Writing in
    /// place empties the old backup first, so a full disk or a crash would leave neither.
    /// </summary>
    public static async Task WriteAsync(string path, byte[] data)
    {
        string staged = $"{path}.{Guid.NewGuid():N}.tmp";
        try
        {
            await using (var file = new FileStream(staged, FileMode.CreateNew, FileAccess.Write))
            {
                await file.WriteAsync(data);
                file.Flush(flushToDisk: true);
            }
            File.Move(staged, path, overwrite: true);
        }
        catch
        {
            try
            {
                File.Delete(staged);
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
            {
                // Preserve the original failure. The leftover copy is encrypted.
            }
            throw;
        }
    }
}
