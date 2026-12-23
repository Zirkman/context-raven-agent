use strict;
use utf8;
use warnings;
use JSON::PP qw(encode_json decode_json);
use Encode qw(encode encode_utf8);
use Cwd qw(realpath);
use FindBin;
use File::Basename qw(dirname);
use POSIX qw(_exit WNOHANG WIFEXITED WEXITSTATUS);
use Time::HiRes qw(clock_gettime CLOCK_MONOTONIC sleep);

# One local stdio connection owns its offers. A restarted connection fails closed.
my %offers;
my %dismissed;
my %running;
my $expired_text = 'This offer has expired. Ask for the files again.';
my $bad_index_text = 'This selection is unavailable. Ask for the files again.';
my $moved_text = 'The file was moved or deleted. Ask for it again.';
my $handoff_error = 'Could not open the file in Context Raven. Check that the app is installed, then try again.';
my $still_opening = 'Context Raven is still opening the file. Wait a moment.';
my $open_timeout = 10;
my $max_files = 12; # Match MAX_FILES in the Claude Code row.
my $markdown_extension = qr/\.(?:md|markdown)\z/i;
# Claude Code normalizes ECMAScript whitespace and counts UTF-16 code units.
my $row_whitespace = qr/[\x{0009}-\x{000D}\x{0020}\x{00A0}\x{1680}\x{2000}-\x{200A}\x{2028}\x{2029}\x{202F}\x{205F}\x{3000}\x{FEFF}]/;
my $uri = 'ui://context-raven/markdown-offer-v5.html';
my %card_uris = map { ("ui://context-raven/markdown-offer-v$_.html", 1) } (3, 4, 5);
my $mime = 'text/html;profile=mcp-app';
my $ui = { ui => { resourceUri => $uri }, 'openai/outputTemplate' => $uri,
           'openai/ui' => { preferredModelDisplayMode => 'inline' } };
my $resource = { uri => $uri, mimeType => $mime, name => 'Markdown offer' };
my $handoff = "$FindBin::Bin/../skills/context-raven/scripts/open.sh";
my $client = ($ENV{CONTEXT_RAVEN_SEEN_CLIENT} // '') eq 'antigravity' ? 'antigravity' : 'codex';
my $string = { type => 'string', minLength => 1 };
my $fields = { path => $string, label => { %$string, maxLength => 80 } };
my $row_text = {type => 'string'};
my $document = { type => 'object', required => [qw(path label)], additionalProperties => JSON::PP::false, properties => $fields };
my $offer = {
    name => 'offer_markdown',
    description => 'Offer local Markdown documents in one clickable row. For multiple documents send files, an ordered array of existing absolute paths and distinct short labels. For one file send path and label. Write labels, heading and hide in the language you use with the user. For English, omit heading and hide to use View: and Hide. The user chooses which document to open. To open a local file in the app yourself, use the open command in the Context Raven skill.',
    inputSchema => { type => 'object', additionalProperties => JSON::PP::false,
                     properties => { %$fields, heading => $row_text, hide => $row_text,
                                     files => { type => 'array', minItems => 1, maxItems => $max_files, items => $document } } },
    _meta => $ui,
};
my $open = {
    name => 'open_offer', description => 'Open only the file bound to this card. To open a local file in the app, use the open command in the Context Raven skill.',
    inputSchema => { type => 'object', required => ['id'], additionalProperties => JSON::PP::false,
                     properties => { id => $string, index => {type => 'integer', minimum => 0} } },
    _meta => { ui => { visibility => ['app'] }, 'openai/widgetAccessible' => JSON::PP::true },
};

my $dismiss = { %$open, name => 'dismiss_offer', description => 'Forget all documents in this card.',
    inputSchema => {type => 'object', required => ['id'], additionalProperties => JSON::PP::false, properties => {id => $string}} };

my $status_tool = { %$dismiss, name => 'offer_status', description => 'Restore the opened document positions for this card.',
    annotations => { readOnlyHint => JSON::PP::true } };
my @tools = ($offer, $open, $dismiss, $status_tool);

sub result {
    my ($text, $error) = @_;
    return { content => [{ type => 'text', text => $text }], isError => $error ? JSON::PP::true : JSON::PP::false };
}

sub open_error {
    my ($text, $retry, %details) = @_;
    return { %{result($text, 1)}, structuredContent => {retry => $retry ? JSON::PP::true : JSON::PP::false, %details} };
}

sub opening_result {
    return open_error($still_opening, 1, opening => JSON::PP::true);
}

sub markdown_target {
    my ($path) = @_;
    return unless defined $path && $path =~ m{\A/} && $path !~ /\0/ && $path =~ $markdown_extension;
    my $target = realpath($path);
    return defined $target && $target =~ $markdown_extension && -f $target ? $target : undef;
}

sub offer_markdown {
    my ($args) = @_;
    my %file_args = %$args;
    my %texts;
    for my $field (qw(heading hide)) {
        my $value = delete $file_args{$field};
        # Match Claude Code's fallback for a value that was not a JSON string.
        next unless encode_json([$value]) =~ /\A\["/;
        $value =~ s/$row_whitespace+/ /g;
        $value =~ s/\A | \z//g;
        return result("`$field` is longer than 30 characters. Use 30 or fewer.", 1)
            if length(encode('UTF-16LE', $value)) > 60;
        $texts{$field} = $value if length($value);
    }
    my $files = exists $file_args{files} ? $file_args{files} : [\%file_args];
    return result('Use files without path or label for a group.', 1) if exists $file_args{files} && keys(%file_args) != 1;
    return result('Give at least one Markdown file.', 1) unless ref($files) eq 'ARRAY' && @$files;
    return result("Give at most $max_files Markdown files.", 1) if @$files > $max_files;
    my (@targets, @labels);
    my %used_labels;
    for my $file (@$files) {
        return result('Each file needs path and label.', 1) unless ref($file) eq 'HASH' && keys(%$file) == 2;
        my ($path, $label) = @$file{qw(path label)};
        return result('Use the absolute path of an existing Markdown file.', 1) unless defined $path && !ref($path);
        return result('Use a short single-line label.', 1) unless defined $label && !ref($label) &&
            $label =~ /\S/ && $label !~ /[[:cntrl:]]/ && length($label) <= 80;
        $label =~ s/\A\s+|\s+\z//g;
        $label =~ s/\s+/ /g;
        return result('Give each document a distinct label.', 1) if $used_labels{$label}++;
        my $target = markdown_target(encode_utf8($path));
        return result('Use the absolute path of an existing Markdown file.', 1) unless defined $target;
        push @targets, $target;
        push @labels, $label;
    }
    open my $random, '<:raw', '/dev/urandom' or die 'Random source unavailable';
    read($random, my $bytes, 24) == 24 or die 'Random source unavailable';
    my $id = unpack('H*', $bytes);
    $offers{$id} = {targets => \@targets, opened => {}};
    my $card = { %texts, offerId => $id, labels => \@labels };
    $card->{label} = $labels[0] if @labels == 1;
    my $reply = { %{result('Markdown offered.')}, _meta => { %$ui, %$card } };
    # Codex sends structuredContent to the model when present, ahead of content.
    $reply->{structuredContent} = $card if $client eq 'antigravity';
    return $reply;
}

sub finish_open {
    my ($offer, $index, $status) = @_;
    if ($status == 0) {
        $offer->{opened}{$index} = 1;
        return result('Opened.');
    }
    if (WIFEXITED($status) && WEXITSTATUS($status) == 2) {
        $offer->{missing}{$index} = 1;
        return open_error($moved_text, 0);
    }
    return open_error($handoff_error, 1);
}

sub reap_openers {
    while (1) {
        my $child = waitpid(-1, WNOHANG);
        next if $child == -1 && $!{EINTR};
        last if $child <= 0;
        my $status = $?;
        my $selection = delete $running{$child} or next;
        my ($id, $index) = @$selection;
        my $offer = $offers{$id} or next; # The card may have been dismissed while this ran.
        delete $offer->{running}{$index};
        finish_open($offer, $index, $status);
    }
}

sub open_offer {
    my ($args) = @_;
    my $id = $args->{id};
    my $offer = defined $id && !ref($id) ? $offers{$id} : undef;
    return open_error($expired_text, 0, expired => JSON::PP::true) unless $offer;
    my $targets = $offer->{targets};
    my $index = exists $args->{index} ? $args->{index} : @$targets == 1 ? 0 : undef;
    return open_error($bad_index_text, 0) unless
        keys(%$args) == (exists $args->{index} ? 2 : 1) && defined $index && !ref($index) &&
        $index =~ /\A(?:0|[1-9][0-9]*)\z/ && $index < @$targets;
    return result('Opened.') if $offer->{opened}{$index};
    return opening_result() if $offer->{running}{$index};
    return open_error($moved_text, 0) if $offer->{missing}{$index};
    my $path = $targets->[$index];
    my $target = markdown_target($path);
    return open_error($moved_text, 0) unless defined $target && $target eq $path;

    my $child = fork();
    return open_error($handoff_error, 1) unless defined $child;
    if ($child == 0) {
        chdir dirname($target) or _exit(1);
        # Reserve both directions of the JSON-RPC stream for the server.
        open(STDOUT, '>&', \*STDERR) && open(STDIN, '<', '/dev/null') or _exit(1);
        # open.sh records the client and the current Git project.
        $ENV{CONTEXT_RAVEN_SEEN_CLIENT} = $client;
        exec '/bin/sh', $handoff, $target or _exit(1);
    }

    my $deadline = clock_gettime(CLOCK_MONOTONIC) + $open_timeout;
    while (1) {
        my $done = waitpid($child, WNOHANG);
        return finish_open($offer, $index, $?) if $done == $child;
        return open_error($handoff_error, 1) if $done == -1 && !$!{EINTR};
        my $remaining = $deadline - clock_gettime(CLOCK_MONOTONIC);
        last if $remaining <= 0;
        sleep($remaining < 0.05 ? $remaining : 0.05);
    }
    $running{$child} = [$id, $index];
    $offer->{running}{$index} = 1;
    return opening_result();
}

sub dispatch {
    my ($method, $params) = @_;
    if ($method eq 'initialize') {
        return { protocolVersion => '2025-11-25', serverInfo => {name => 'context-raven-local', version => '1'},
                 capabilities => {tools => {}, resources => {}} };
    }
    return {} if $method eq 'ping';
    return {tools => \@tools} if $method eq 'tools/list';
    return {resources => [$resource]} if $method eq 'resources/list';
    return {resourceTemplates => []} if $method eq 'resources/templates/list';
    if ($method eq 'resources/read' && exists $card_uris{$params->{uri} // ''}) {
        open my $html, '<:encoding(UTF-8)', "$FindBin::Bin/card.html" or die 'Card unavailable';
        local $/;
        return {contents => [{%$resource, uri => $params->{uri}, text => scalar(<$html>), _meta => {
            'openai/ui' => {availableDisplayModes => ['inline'], preferredDisplayMode => 'inline'},
            'openai/widgetPrefersBorder' => JSON::PP::false }}]};
    }
    if ($method eq 'tools/call') {
        my $name = $params->{name} // '';
        die {code => -32602, message => 'Unknown tool'} unless grep { $_->{name} eq $name } @tools;
        my $args = $params->{arguments};
        if ($name eq 'open_offer') {
            return open_error($bad_index_text, 0) unless ref($args) eq 'HASH';
            return open_offer($args);
        }
        return result('Invalid arguments.', 1) unless ref($args) eq 'HASH';
        return offer_markdown($args) if $name eq 'offer_markdown';
        if ($name eq 'offer_status') {
            my $id = $args->{id};
            return result('Invalid arguments.', 1) unless keys(%$args) == 1 && defined $id && !ref($id);
            my $offer = $offers{$id};
            my $state = $offer ? {opened => [map { 0 + $_ } keys %{$offer->{opened}}]}
                : $dismissed{$id} ? {dismissed => JSON::PP::true} : {expired => JSON::PP::true};
            return { %{result('Offer state.')}, structuredContent => $state };
        }
        if ($name eq 'dismiss_offer') {
            return result('Invalid arguments.', 1) unless keys(%$args) == 1 && defined $args->{id} && !ref($args->{id});
            $dismissed{$args->{id}} = 1 if delete $offers{$args->{id}};
            return result('Dismissed.');
        }
    }
    return undef;
}

binmode STDIN, ':raw';
binmode STDOUT, ':raw';
$| = 1;
while (<STDIN>) {
    reap_openers();
    my $request = eval { decode_json($_) };
    next unless ref($request) eq 'HASH' && exists $request->{id};
    my $reply = {jsonrpc => '2.0', id => $request->{id}};
    my $value = eval { dispatch($request->{method} // '', $request->{params} // {}) };
    if (defined $value) { $reply->{result} = $value }
    elsif (ref($@) eq 'HASH') { $reply->{error} = $@ }
    else { $reply->{error} = {code => $@ ? -32603 : -32601, message => $@ ? 'Request failed' : 'Unknown method or resource'} }
    print encode_json($reply), "\n";
}
