use strict;
use utf8;
use warnings;
use JSON::PP qw(encode_json decode_json);
use Encode qw(encode encode_utf8);
use Cwd qw(realpath);
use FindBin;
use File::Basename qw(dirname);
use POSIX qw(_exit);

# One local stdio connection owns its offers. A restarted connection fails closed.
my %offers;
my %dismissed;
my $expired_text = 'This offer has expired. Ask for the files again.';
my $bad_index_text = 'This selection is unavailable. Ask for the files again.';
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
my $string = { type => 'string', minLength => 1 };
my $fields = { path => $string, label => { %$string, maxLength => 80 } };
my $row_text = {type => 'string'};
my $document = { type => 'object', required => [qw(path label)], additionalProperties => JSON::PP::false, properties => $fields };
my $offer = {
    name => 'offer_markdown',
    description => 'Offer local Markdown documents in one clickable row. For multiple documents send files, an ordered array of existing absolute paths and distinct short labels. For one file send path and label. Write labels, heading and hide in the language you use with the user. For English, omit heading and hide to use View: and Hide. The user chooses which document to open.',
    inputSchema => { type => 'object', additionalProperties => JSON::PP::false,
                     properties => { %$fields, heading => $row_text, hide => $row_text,
                                     files => { type => 'array', minItems => 1, items => $document } } },
    _meta => $ui,
};
my $open = {
    name => 'open_offer', description => 'Open the file bound to this card.',
    inputSchema => { type => 'object', required => ['id'], additionalProperties => JSON::PP::false,
                     properties => { id => $string, index => {type => 'integer', minimum => 0} } },
    _meta => { ui => { visibility => ['app'] }, 'openai/widgetAccessible' => JSON::PP::true },
};

my $dismiss = { %$open, name => 'dismiss_offer', description => 'Forget all documents in this card.',
    inputSchema => {type => 'object', required => ['id'], additionalProperties => JSON::PP::false, properties => {id => $string}} };

my $status_tool = { %$dismiss, name => 'offer_status', description => 'Restore the opened document positions for this card.',
    annotations => { readOnlyHint => JSON::PP::true } };

sub result {
    my ($text, $error) = @_;
    return { content => [{ type => 'text', text => $text }], isError => $error ? JSON::PP::true : JSON::PP::false };
}

sub open_error {
    my ($text, $retry) = @_;
    return { %{result($text, 1)}, structuredContent => {retry => $retry ? JSON::PP::true : JSON::PP::false} };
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
    my $meta = { %$ui, %texts, offerId => $id, labels => \@labels };
    $meta->{label} = $labels[0] if @labels == 1;
    return { %{result('Markdown offered.')}, _meta => $meta };
}

sub open_offer {
    my ($args) = @_;
    my $id = $args->{id};
    return open_error($expired_text, 0) unless defined $id && !ref($id) && exists $offers{$id};
    my $targets = $offers{$id}{targets};
    my $index = exists $args->{index} ? $args->{index} : @$targets == 1 ? 0 : undef;
    return open_error($bad_index_text, 0) unless
        keys(%$args) == (exists $args->{index} ? 2 : 1) && defined $index && !ref($index) &&
        $index =~ /\A(?:0|[1-9][0-9]*)\z/ && $index < @$targets;
    my $path = $targets->[$index];
    my $target = markdown_target($path);
    return open_error('The file was moved or deleted. Ask for it again.', 0) unless defined $target && $target eq $path;

    my $handoff_error = 'Could not open the file in Context Raven. Check that the app is installed, then try again.';
    # Keep a chdir failure distinct from any exit code returned by open.sh.
    pipe(my $folder_status, my $report_folder_failure) or return open_error($handoff_error, 1);
    my $child = fork();
    return open_error($handoff_error, 1) unless defined $child;
    if ($child == 0) {
        close $folder_status;
        if (!chdir dirname($target)) {
            syswrite($report_folder_failure, '1');
            _exit(1);
        }
        close $report_folder_failure;
        # Stdout carries JSON-RPC to Codex: nothing the opener prints may reach it.
        open(STDOUT, '>&', \*STDERR) && open(STDIN, '<', '/dev/null') or _exit(1);
        # open.sh records the client and the current Git project.
        $ENV{CONTEXT_RAVEN_SEEN_CLIENT} = 'codex';
        exec 'sh', $handoff, $target or _exit(1);
    }
    close $report_folder_failure;
    return open_error($handoff_error, 1) unless waitpid($child, 0) == $child;
    my $status = $?;
    return open_error('The folder is unavailable. Try again.', 1) if sysread($folder_status, my $reason, 1);
    return open_error($handoff_error, 1) if $status != 0;
    $offers{$id}{opened}{$index} = 1;
    return result('Opened.');
}

sub dispatch {
    my ($method, $params) = @_;
    if ($method eq 'initialize') {
        return { protocolVersion => '2025-11-25', serverInfo => {name => 'context-raven-local', version => '1'},
                 capabilities => {tools => {}, resources => {}} };
    }
    return {} if $method eq 'ping';
    return {tools => [$offer, $open, $dismiss, $status_tool]} if $method eq 'tools/list';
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
        my $args = $params->{arguments};
        if ($params->{name} eq 'open_offer') {
            return open_error($bad_index_text, 0) unless ref($args) eq 'HASH';
            return open_offer($args);
        }
        return result('Invalid arguments.', 1) unless ref($args) eq 'HASH';
        return offer_markdown($args) if $params->{name} eq 'offer_markdown';
        if ($params->{name} eq 'offer_status') {
            my $id = $args->{id};
            return result('Invalid arguments.', 1) unless keys(%$args) == 1 && defined $id && !ref($id);
            my $offer = $offers{$id};
            my $state = $offer ? {opened => [map { 0 + $_ } keys %{$offer->{opened}}]}
                : $dismissed{$id} ? {dismissed => JSON::PP::true} : {expired => JSON::PP::true};
            return { %{result('Offer state.')}, structuredContent => $state };
        }
        if ($params->{name} eq 'dismiss_offer') {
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
    my $request = eval { decode_json($_) };
    next unless ref($request) eq 'HASH' && exists $request->{id};
    my $reply = {jsonrpc => '2.0', id => $request->{id}};
    my $value = eval { dispatch($request->{method} // '', $request->{params} // {}) };
    if (defined $value) { $reply->{result} = $value }
    else { $reply->{error} = {code => $@ ? -32603 : -32601, message => $@ ? 'Request failed' : 'Unknown method or resource'} }
    print encode_json($reply), "\n";
}
