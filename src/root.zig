//! OpenAPI to Hurl converter library
const std = @import("std");

pub const OpenApiError = error{
    InvalidOpenApiVersion,
    MissingPaths,
    InvalidJson,
    HttpRequestFailed,
    UnresolvableRef,
    CircularReference,
};

pub const Operation = struct {
    method: []const u8,
    path: []const u8,
    tags: []const []const u8,
    summary: ?[]const u8,
    description: ?[]const u8,
    parameters: []const Parameter,
    request_body: ?RequestBody,
    raw_json: std.json.Value,

    pub const Parameter = struct {
        name: []const u8,
        in: []const u8, // "query", "path", "header"
        required: bool,
        example: ?std.json.Value,
        schema: ?std.json.Value,
    };

    pub const RequestBody = struct {
        content_type: []const u8,
        schema: ?std.json.Value,
        example: ?std.json.Value,
    };
};

pub const HurlGenerator = struct {
    allocator: std.mem.Allocator,
    root_json: std.json.Value,
    parsed: std.json.Parsed(std.json.Value),
    output_dir: std.fs.Dir,
    output_path: []const u8,

    pub fn init(allocator: std.mem.Allocator, json_data: []const u8, output_path: []const u8) !HurlGenerator {
        const parsed = std.json.parseFromSlice(std.json.Value, allocator, json_data, .{}) catch {
            return OpenApiError.InvalidJson;
        };

        const root = parsed.value;

        // Validate OpenAPI version
        if (root.object.get("openapi")) |version| {
            const ver_str = version.string;
            if (!std.mem.startsWith(u8, ver_str, "3.0")) {
                parsed.deinit();
                return OpenApiError.InvalidOpenApiVersion;
            }
        } else {
            parsed.deinit();
            return OpenApiError.InvalidOpenApiVersion;
        }

        // Check paths exist
        if (root.object.get("paths") == null) {
            parsed.deinit();
            return OpenApiError.MissingPaths;
        }

        // Create output directory
        std.fs.cwd().makePath(output_path) catch |err| {
            std.debug.print("Failed to create output directory: {}\n", .{err});
            parsed.deinit();
            return err;
        };

        const output_dir = std.fs.cwd().openDir(output_path, .{}) catch |err| {
            std.debug.print("Failed to open output directory: {}\n", .{err});
            parsed.deinit();
            return err;
        };

        return HurlGenerator{
            .allocator = allocator,
            .root_json = root,
            .parsed = parsed,
            .output_dir = output_dir,
            .output_path = output_path,
        };
    }

    pub fn deinit(self: *HurlGenerator) void {
        self.output_dir.close();
        self.parsed.deinit();
    }

    pub fn generate(self: *HurlGenerator) !void {
        const paths = self.root_json.object.get("paths").?.object;

        var path_iter = paths.iterator();
        while (path_iter.next()) |path_entry| {
            const path = path_entry.key_ptr.*;
            const methods = path_entry.value_ptr.*.object;

            var method_iter = methods.iterator();
            while (method_iter.next()) |method_entry| {
                const method = method_entry.key_ptr.*;
                const op_obj = method_entry.value_ptr.*;

                // Skip non-operation fields like "parameters"
                if (std.mem.eql(u8, method, "parameters") or
                    std.mem.eql(u8, method, "summary") or
                    std.mem.eql(u8, method, "description") or
                    std.mem.eql(u8, method, "servers"))
                {
                    continue;
                }

                try self.generateHurlFile(method, path, op_obj);
            }
        }
    }

    fn generateHurlFile(self: *HurlGenerator, method: []const u8, path: []const u8, op: std.json.Value) !void {
        // Get tag (first one, or empty for root)
        var tag_folder: ?[]const u8 = null;
        if (op.object.get("tags")) |tags_val| {
            if (tags_val.array.items.len > 0) {
                const tag = tags_val.array.items[0].string;
                tag_folder = try self.toKebabCase(tag);
            }
        }
        defer if (tag_folder) |folder| self.allocator.free(folder);

        // Generate filename
        const filename = try self.generateFilename(method, path);
        defer self.allocator.free(filename);

        // Create tag subfolder if needed
        if (tag_folder) |folder| {
            self.output_dir.makePath(folder) catch {};
        }

        // Build full path
        var file_path_buf: [1024]u8 = undefined;
        const file_path = if (tag_folder) |folder|
            std.fmt.bufPrint(&file_path_buf, "{s}/{s}", .{ folder, filename }) catch return error.OutOfMemory
        else
            std.fmt.bufPrint(&file_path_buf, "{s}", .{filename}) catch return error.OutOfMemory;

        // Create file
        const file = self.output_dir.createFile(file_path, .{}) catch |err| {
            std.debug.print("Failed to create file {s}: {}\n", .{ file_path, err });
            return err;
        };
        defer file.close();

        // Generate hurl content
        const content = try self.generateHurlContent(method, path, op);
        defer self.allocator.free(content);

        try file.writeAll(content);

        std.debug.print("Generated: {s}/{s}\n", .{ self.output_path, file_path });
    }

    fn generateHurlContent(self: *HurlGenerator, method: []const u8, path: []const u8, op: std.json.Value) ![]u8 {
        var content: std.ArrayListUnmanaged(u8) = .empty;
        const writer = content.writer(self.allocator);

        // Comment with method and path - uppercase the method
        var method_upper_buf: [10]u8 = undefined;
        const method_upper = std.ascii.upperString(&method_upper_buf, method);
        try writer.print("# {s} {s}\n", .{ method_upper[0..method.len], path });

        // Summary/description comment
        if (op.object.get("summary")) |summary| {
            try writer.print("# {s}\n", .{summary.string});
        } else if (op.object.get("description")) |desc| {
            const desc_str = desc.string;
            // Only first line
            var line_end: usize = 0;
            for (desc_str, 0..) |c, i| {
                if (c == '\n') {
                    line_end = i;
                    break;
                }
                line_end = i + 1;
            }
            try writer.print("# {s}\n", .{desc_str[0..line_end]});
        }

        try writer.writeAll("\n");

        // Build query string from parameters
        var query_params: std.ArrayListUnmanaged(u8) = .empty;
        defer query_params.deinit(self.allocator);

        if (op.object.get("parameters")) |params| {
            var first_query = true;
            for (params.array.items) |param| {
                const in_val = param.object.get("in") orelse continue;
                if (std.mem.eql(u8, in_val.string, "query")) {
                    const param_name = param.object.get("name").?.string;

                    // Get example value
                    var example_val: []const u8 = undefined;
                    var example_buf: [256]u8 = undefined;

                    if (param.object.get("example")) |ex| {
                        example_val = switch (ex) {
                            .string => |s| s,
                            .integer => |i| std.fmt.bufPrint(&example_buf, "{d}", .{i}) catch "{value}",
                            .bool => |b| if (b) "true" else "false",
                            else => std.fmt.bufPrint(&example_buf, "{{{s}}}", .{param_name}) catch "{value}",
                        };
                    } else {
                        example_val = std.fmt.bufPrint(&example_buf, "{{{s}}}", .{param_name}) catch "{value}";
                    }

                    if (first_query) {
                        try query_params.writer(self.allocator).print("?{s}={s}", .{ param_name, example_val });
                        first_query = false;
                    } else {
                        try query_params.writer(self.allocator).print("&{s}={s}", .{ param_name, example_val });
                    }
                }
            }
        }

        try writer.print("{s} https://{{{{base_url}}}}{s}{s}\n", .{ method_upper[0..method.len], path, query_params.items });

        // Headers
        try writer.writeAll("Authorization: Bearer {{access_token}}\n");

        // Check if we need Content-Type
        const has_body = op.object.get("requestBody") != null;
        if (has_body) {
            try writer.writeAll("Content-Type: application/json\n");
        }

        // Request body
        if (op.object.get("requestBody")) |req_body| {
            try writer.writeAll("\n");

            // Try to get example
            if (self.getRequestBodyExample(req_body)) |example_json| {
                const example_str = try self.jsonToString(example_json);
                defer self.allocator.free(example_str);
                try writer.writeAll(example_str);
                try writer.writeAll("\n");
            } else if (self.getRequestBodySchema(req_body)) |schema| {
                // Generate from schema
                const generated = try self.generateExampleFromSchema(schema, 0);
                defer self.allocator.free(generated);
                try writer.writeAll(generated);
                try writer.writeAll("\n");
            }
        }

        return content.toOwnedSlice(self.allocator);
    }

    fn getRequestBodyExample(self: *HurlGenerator, req_body: std.json.Value) ?std.json.Value {
        _ = self;
        const content = req_body.object.get("content") orelse return null;

        // Try application/json
        const json_content = content.object.get("application/json") orelse return null;

        // Try direct example
        if (json_content.object.get("example")) |ex| {
            return ex;
        }

        // Try examples object (first one)
        if (json_content.object.get("examples")) |examples| {
            var iter = examples.object.iterator();
            if (iter.next()) |entry| {
                if (entry.value_ptr.*.object.get("value")) |val| {
                    return val;
                }
            }
        }

        return null;
    }

    fn getRequestBodySchema(self: *HurlGenerator, req_body: std.json.Value) ?std.json.Value {
        const content = req_body.object.get("content") orelse return null;
        const json_content = content.object.get("application/json") orelse return null;
        const schema = json_content.object.get("schema") orelse return null;

        // Resolve $ref if present
        return self.resolveRef(schema);
    }

    fn resolveRef(self: *HurlGenerator, schema: std.json.Value) ?std.json.Value {
        if (schema.object.get("$ref")) |ref| {
            const ref_str = ref.string;
            // Parse #/components/schemas/Name
            if (std.mem.startsWith(u8, ref_str, "#/components/schemas/")) {
                const schema_name = ref_str[21..];
                if (self.root_json.object.get("components")) |components| {
                    if (components.object.get("schemas")) |schemas| {
                        return schemas.object.get(schema_name);
                    }
                }
            }
            return null;
        }
        return schema;
    }

    fn generateExampleFromSchema(self: *HurlGenerator, schema: std.json.Value, depth: usize) ![]u8 {
        if (depth > 10) {
            return self.allocator.dupe(u8, "{}");
        }

        const resolved = self.resolveRef(schema) orelse return self.allocator.dupe(u8, "null");

        // Check for example first
        if (resolved.object.get("example")) |ex| {
            return self.jsonToString(ex);
        }

        // Check for default
        if (resolved.object.get("default")) |def| {
            return self.jsonToString(def);
        }

        // Check for enum (use first value)
        if (resolved.object.get("enum")) |enum_vals| {
            if (enum_vals.array.items.len > 0) {
                return self.jsonToString(enum_vals.array.items[0]);
            }
        }

        const type_val = resolved.object.get("type") orelse return self.allocator.dupe(u8, "null");
        const type_str = type_val.string;

        if (std.mem.eql(u8, type_str, "string")) {
            // Check format
            if (resolved.object.get("format")) |fmt| {
                if (std.mem.eql(u8, fmt.string, "date-time")) {
                    return self.allocator.dupe(u8, "\"2024-01-01T00:00:00Z\"");
                } else if (std.mem.eql(u8, fmt.string, "date")) {
                    return self.allocator.dupe(u8, "\"2024-01-01\"");
                } else if (std.mem.eql(u8, fmt.string, "email")) {
                    return self.allocator.dupe(u8, "\"user@example.com\"");
                } else if (std.mem.eql(u8, fmt.string, "uuid")) {
                    return self.allocator.dupe(u8, "\"00000000-0000-0000-0000-000000000000\"");
                } else if (std.mem.eql(u8, fmt.string, "uri")) {
                    return self.allocator.dupe(u8, "\"https://example.com\"");
                }
            }
            return self.allocator.dupe(u8, "\"string\"");
        } else if (std.mem.eql(u8, type_str, "integer")) {
            return self.allocator.dupe(u8, "0");
        } else if (std.mem.eql(u8, type_str, "number")) {
            return self.allocator.dupe(u8, "0.0");
        } else if (std.mem.eql(u8, type_str, "boolean")) {
            return self.allocator.dupe(u8, "false");
        } else if (std.mem.eql(u8, type_str, "array")) {
            if (resolved.object.get("items")) |items| {
                const item_example = try self.generateExampleFromSchema(items, depth + 1);
                defer self.allocator.free(item_example);
                var result: std.ArrayListUnmanaged(u8) = .empty;
                try result.writer(self.allocator).print("[\n  {s}\n]", .{item_example});
                return result.toOwnedSlice(self.allocator);
            }
            return self.allocator.dupe(u8, "[]");
        } else if (std.mem.eql(u8, type_str, "object")) {
            var result: std.ArrayListUnmanaged(u8) = .empty;
            const writer = result.writer(self.allocator);
            try writer.writeAll("{\n");

            if (resolved.object.get("properties")) |props| {
                var first = true;
                var prop_iter = props.object.iterator();
                while (prop_iter.next()) |prop_entry| {
                    if (!first) {
                        try writer.writeAll(",\n");
                    }
                    first = false;

                    const prop_name = prop_entry.key_ptr.*;
                    const prop_schema = prop_entry.value_ptr.*;
                    const prop_example = try self.generateExampleFromSchema(prop_schema, depth + 1);
                    defer self.allocator.free(prop_example);

                    try writer.print("  \"{s}\": {s}", .{ prop_name, prop_example });
                }
            }

            try writer.writeAll("\n}");
            return result.toOwnedSlice(self.allocator);
        }

        return self.allocator.dupe(u8, "null");
    }

    fn jsonToString(self: *HurlGenerator, value: std.json.Value) ![]u8 {
        return std.json.Stringify.valueAlloc(self.allocator, value, .{ .whitespace = .indent_2 });
    }

    fn generateFilename(self: *HurlGenerator, method: []const u8, path: []const u8) ![]const u8 {
        // Get verb prefix
        const verb = if (std.mem.eql(u8, method, "post"))
            "create"
        else if (std.mem.eql(u8, method, "get"))
            "fetch"
        else if (std.mem.eql(u8, method, "delete"))
            "delete"
        else if (std.mem.eql(u8, method, "put"))
            "update"
        else if (std.mem.eql(u8, method, "patch"))
            "patch"
        else
            method;

        // Extract last meaningful segment(s) from path
        // Skip path parameters like {id}
        var segments = std.mem.splitScalar(u8, path, '/');
        var last_meaningful: ?[]const u8 = null;
        var second_last: ?[]const u8 = null;

        while (segments.next()) |seg| {
            if (seg.len == 0) continue;
            if (seg[0] == '{') continue; // Skip path params

            second_last = last_meaningful;
            last_meaningful = seg;
        }

        // Use the last meaningful segment, singularized if needed for delete
        var name_buf: [256]u8 = undefined;
        var name: []const u8 = last_meaningful orelse "resource";

        // For delete operations, try to singularize the name
        if (std.mem.eql(u8, method, "delete") and name.len > 1 and name[name.len - 1] == 's') {
            // Check if the path ends with a param (e.g., /figures/{figureId})
            // In that case, use singular
            var path_segments = std.mem.splitScalar(u8, path, '/');
            var last_seg: []const u8 = "";
            while (path_segments.next()) |seg| {
                if (seg.len > 0) last_seg = seg;
            }
            if (last_seg.len > 0 and last_seg[0] == '{') {
                // Singularize
                name = name[0 .. name.len - 1];
            }
        }

        const result = std.fmt.bufPrint(&name_buf, "{s}-{s}.hurl", .{ verb, name }) catch return error.OutOfMemory;
        return self.allocator.dupe(u8, result);
    }

    fn toKebabCase(self: *HurlGenerator, input: []const u8) ![]const u8 {
        var result: std.ArrayListUnmanaged(u8) = .empty;

        for (input) |c| {
            if (c == ' ') {
                try result.append(self.allocator, '-');
            } else if (c >= 'A' and c <= 'Z') {
                try result.append(self.allocator, c + 32); // lowercase
            } else {
                try result.append(self.allocator, c);
            }
        }

        return result.toOwnedSlice(self.allocator);
    }
};

pub fn fetchOpenApiSpec(allocator: std.mem.Allocator, url: []const u8) ![]u8 {
    var client: std.http.Client = .{ .allocator = allocator };
    defer client.deinit();

    const uri = std.Uri.parse(url) catch {
        return OpenApiError.HttpRequestFailed;
    };

    var req = client.request(.GET, uri, .{}) catch {
        return OpenApiError.HttpRequestFailed;
    };
    defer req.deinit();

    req.sendBodiless() catch {
        return OpenApiError.HttpRequestFailed;
    };

    var redirect_buffer: [8 * 1024]u8 = undefined;
    var response = req.receiveHead(&redirect_buffer) catch {
        return OpenApiError.HttpRequestFailed;
    };

    if (response.head.status != .ok) {
        return OpenApiError.HttpRequestFailed;
    }

    // Read body using allocRemaining
    var transfer_buffer: [8192]u8 = undefined;
    const reader = response.reader(&transfer_buffer);

    const body = reader.allocRemaining(allocator, std.Io.Limit.limited(10 * 1024 * 1024)) catch {
        return OpenApiError.HttpRequestFailed;
    };

    return body;
}

test "toKebabCase" {
    const allocator = std.testing.allocator;
    var gen = HurlGenerator{
        .allocator = allocator,
        .root_json = undefined,
        .parsed = undefined,
        .output_dir = undefined,
        .output_path = "",
    };

    const result = try gen.toKebabCase("My Tag Foo");
    defer allocator.free(result);
    try std.testing.expectEqualStrings("my-tag-foo", result);
}

test "generateFilename" {
    const allocator = std.testing.allocator;
    var gen = HurlGenerator{
        .allocator = allocator,
        .root_json = undefined,
        .parsed = undefined,
        .output_dir = undefined,
        .output_path = "",
    };

    {
        const result = try gen.generateFilename("post", "/my-path-foo/{someId}/figures");
        defer allocator.free(result);
        try std.testing.expectEqualStrings("create-figures.hurl", result);
    }

    {
        const result = try gen.generateFilename("get", "/my-path-foo/choices");
        defer allocator.free(result);
        try std.testing.expectEqualStrings("fetch-choices.hurl", result);
    }

    {
        const result = try gen.generateFilename("delete", "/my-path-foo/{someId}/figures/{figureId}");
        defer allocator.free(result);
        try std.testing.expectEqualStrings("delete-figure.hurl", result);
    }
}
