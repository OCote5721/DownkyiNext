using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.Json.Serialization.Metadata;

namespace DownKyi.Windows.Core;

[JsonSourceGenerationOptions(JsonSerializerDefaults.Web, WriteIndented = true)]
[JsonSerializable(typeof(Preferences))]
[JsonSerializable(typeof(QueueSnapshot))]
[JsonSerializable(typeof(PlaybackSelection))]
[JsonSerializable(typeof(MuxPlan))]
[JsonSerializable(typeof(JobRunner.SavedOutputs))]
[JsonSerializable(typeof(HttpTransfer.Checkpoint))]
[JsonSerializable(typeof(LocalFiles.PublishCheckpoint))]
[JsonSerializable(typeof(long?))]
[JsonSerializable(typeof(string))]
[JsonSerializable(typeof(AriaRequest))]
[JsonSerializable(typeof(string[]))]
[JsonSerializable(typeof(Dictionary<string, string>))]
[JsonSerializable(typeof(int))]
internal sealed partial class PersistenceJson : JsonSerializerContext
{
    internal static JsonTypeInfo<T> For<T>() =>
        Default.GetTypeInfo(typeof(T)) as JsonTypeInfo<T>
        ?? throw new NotSupportedException($"No JSON metadata for {typeof(T)}.");
}

internal sealed record AriaRequest(string Jsonrpc, string Id, string Method, object[] Params);
