using System.Text.Json;
using FluentAssertions;
using Xunit;

namespace Otpeek.Core.Tests;

/// <summary>
/// The Widget Board gives a small widget about 146 px of height, and the card body
/// already fills it, so an "actions" row at the bottom of the card is clipped and
/// never shown. Every control the small layout needs must live in the body.
/// </summary>
public class WidgetTemplateTests
{
    private static JsonElement LoadTemplate()
    {
        string path = Path.Combine(AppContext.BaseDirectory, "Widget", "OtpWidgetTemplate.json");
        return JsonDocument.Parse(File.ReadAllText(path)).RootElement;
    }

    private static IEnumerable<string> Verbs(JsonElement element)
    {
        if (element.ValueKind == JsonValueKind.Object)
        {
            if (element.TryGetProperty("verb", out var verb) && verb.ValueKind == JsonValueKind.String)
                yield return verb.GetString()!;
            foreach (var property in element.EnumerateObject())
                foreach (var nested in Verbs(property.Value))
                    yield return nested;
        }
        else if (element.ValueKind == JsonValueKind.Array)
        {
            foreach (var item in element.EnumerateArray())
                foreach (var nested in Verbs(item))
                    yield return nested;
        }
    }

    [Fact]
    public void Template_HasNoCardActions()
    {
        LoadTemplate().TryGetProperty("actions", out _).Should().BeFalse(
            "card-level actions are clipped in the small Widget Board size");
    }

    [Fact]
    public void SmallLayout_CanCopyAndSwitchAccounts()
    {
        var small = LoadTemplate().GetProperty("body").EnumerateArray()
            .Single(b => b.TryGetProperty("$when", out var when) &&
                         when.GetString() == "${$host.widgetSize == 'small'}");

        Verbs(small).Should().Contain(new[] { "copy", "prev", "next" });
    }

    [Fact]
    public void SmallLayout_ShowsCopiedStatus()
    {
        string small = LoadTemplate().GetProperty("body").EnumerateArray()
            .Single(b => b.TryGetProperty("$when", out var when) &&
                         when.GetString() == "${$host.widgetSize == 'small'}")
            .GetRawText();

        small.Should().Contain("${statusLabel}").And.Contain("${statusColor}");
    }
}
