const std = @import("std");
const hurl_openapi = @import("hurl_openapi");

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    // Parse command line arguments
    const args = try std.process.argsAlloc(allocator);
    defer std.process.argsFree(allocator, args);

    if (args.len != 3) {
        std.debug.print("Usage: hurl-openapi <openapi-url> <output-folder>\n", .{});
        std.debug.print("\nExample:\n", .{});
        std.debug.print("  hurl-openapi https://api.example.com/openapi.json ./hurl-tests\n", .{});
        std.process.exit(1);
    }

    const url = args[1];
    const output_path = args[2];

    std.debug.print("Fetching OpenAPI spec from: {s}\n", .{url});

    // Fetch the OpenAPI specification
    const json_data = hurl_openapi.fetchOpenApiSpec(allocator, url) catch |err| {
        std.debug.print("Error fetching OpenAPI spec: {}\n", .{err});
        std.process.exit(1);
    };
    defer allocator.free(json_data);

    std.debug.print("Downloaded {d} bytes\n", .{json_data.len});

    // Initialize generator and generate hurl files
    var generator = hurl_openapi.HurlGenerator.init(allocator, json_data, output_path) catch |err| {
        std.debug.print("Error initializing generator: {}\n", .{err});
        std.process.exit(1);
    };
    defer generator.deinit();

    generator.generate() catch |err| {
        std.debug.print("Error generating hurl files: {}\n", .{err});
        std.process.exit(1);
    };

    std.debug.print("\nDone! Hurl files generated in: {s}\n", .{output_path});
}

test "simple test" {
    const gpa = std.testing.allocator;
    var list: std.ArrayList(i32) = .empty;
    defer list.deinit(gpa);
    try list.append(gpa, 42);
    try std.testing.expectEqual(@as(i32, 42), list.pop());
}
