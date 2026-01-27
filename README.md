# hurl-openapi

A Zig tool that converts OpenAPI 3.0 specifications into [Hurl](https://hurl.dev/) request files.

## Features

- Downloads OpenAPI spec from a URL
- Creates subfolders for each API tag (kebab-cased)
- Generates `.hurl` files with proper naming conventions
- Includes request bodies from schema examples
- Adds query parameters with example values
- Supports `Authorization: Bearer` header

## Installation

Requires Zig 0.15.2 or later.

```bash
zig build -Doptimize=ReleaseFast
```

The executable will be at `zig-out/bin/hurl_openapi`.

## Usage

```bash
hurl-openapi <openapi-url> <output-folder>
```

### Example

```bash
hurl-openapi https://api.example.com/swagger/v1/swagger.json ./hurl-tests
```

This will create a folder structure like:

```
hurl-tests/
├── my-path-foo/
│   ├── create-figures.hurl
│   ├── fetch-choices.hurl
│   └── delete-figure.hurl
├── user/
│   ├── fetch-users.hurl
│   └── fetch-photo.hurl
└── ...
```

## Generated File Format

Each `.hurl` file follows this format:

```hurl
# POST /my-path-foos/{someId}/figures
# Upload a figure for a My Path Foo

POST https://{{base_url}}/my-path-foos/{someId}/figures
Authorization: Bearer {{access_token}}
Content-Type: application/json

{
  "name": "string",
  "data": "string"
}
```

## File Naming Convention

| HTTP Method | Verb Prefix |
|-------------|-------------|
| POST        | `create-`   |
| GET         | `fetch-`    |
| DELETE      | `delete-`   |
| PUT         | `update-`   |
| PATCH       | `patch-`    |

## Variables

The generated Hurl files use the following variables:

- `{{base_url}}` - API base URL (without protocol)
- `{{access_token}}` - Bearer token for authentication

Run with:

```bash
hurl --variable base_url=api.example.com --variable access_token=YOUR_TOKEN ./hurl-tests/**/*.hurl
```

## Development

```bash
# Build
zig build

# Run tests
zig build test

# Run directly
zig build run -- <openapi-url> <output-folder>
```

## License

MIT


Examples: 2