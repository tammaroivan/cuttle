## README with credits
# tidepool

A tiny, dependency-free scheduler for Deno and Bun.

## Install

    deno add jsr:@tidepool/core

## Usage

    import { every } from "@tidepool/core";
    every("5m", () => syncInbox());

Works with Deno Deploy, Cloudflare Workers and Vercel Edge Functions. Cron syntax follows the POSIX spec, with the Quartz extensions for seconds.

## Credits

Created by {{NAME:Elif Demir}}. The cron parser is adapted from work by {{NAME:Marcus Oyelaran}}, and the logo was drawn by {{NAME:Sage Whitfield}}.

## License

MIT © {{NAME:Elif Demir}}
