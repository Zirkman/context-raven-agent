use strict;
use utf8;
use warnings;
use JSON::PP qw(encode_json decode_json);
use Encode qw(encode_utf8);
use Cwd qw(realpath);
use FindBin;
use File::Basename qw(dirname);

# One local stdio connection owns its offers. A restarted connection fails closed.
my %offers;
my $uri = 'ui://context-raven/markdown-offer-v5.html';
my %card_uris = map { ("ui://context-raven/markdown-offer-v$_.html", 1) } (3, 4, 5);
my $mime = 'text/html;profile=mcp-app';
my $ui = { ui => { resourceUri => $uri }, 'openai/outputTemplate' => $uri,
           'openai/ui' => { preferredModelDisplayMode => 'inline' } };
my $resource = { uri => $uri, mimeType => $mime, name => 'Markdown offer' };
my $handoff = "$FindBin::Bin/../skills/context-raven/scripts/open.sh";
my $string = { type => 'string', minLength => 1 };
my $fields = { path => $string, label => { %$string, maxLength => 80 } };
my $document = { type => 'object', required => [qw(path label)], additionalProperties => JSON::PP::false, properties => $fields };
my $offer = {
    name => 'offer_markdown',
    description => 'Offer local Markdown documents in one clickable row. For multiple documents send files, an ordered array of existing absolute paths and distinct short labels in the user’s language. For one file send path and label. The user chooses which document to open.',
    inputSchema => { type => 'object', additionalProperties => JSON::PP::false,
                     properties => { %$fields, files => { type => 'array', minItems => 1, items => $document } } },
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

sub markdown_target {
    my ($path) = @_;
    return unless defined $path && $path =~ m{\A/} && $path !~ /\0/ && $path =~ /\.md\z/i && -f $path;
    my $target = realpath($path);
    return defined $target && $target =~ /\.md\z/i ? $target : undef;
}

sub offer_markdown {
    my ($args) = @_;
    my $files = exists $args->{files} ? $args->{files} : [$args];
    return result('Use files alone for a group.', 1) if exists $args->{files} && keys(%$args) != 1;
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
        my @stat = defined $target ? stat($target) : ();
        return result('Use the absolute path of an existing Markdown file.', 1) unless @stat;
        push @targets, [$target, @stat[0,1]];
        push @labels, $label;
    }
    open my $random, '<:raw', '/dev/urandom' or die 'Random source unavailable';
    read($random, my $bytes, 24) == 24 or die 'Random source unavailable';
    my $id = unpack('H*', $bytes);
    $offers{$id} = {targets => \@targets, opened => {}};
    my $meta = { %$ui, offerId => $id, labels => \@labels };
    $meta->{label} = $labels[0] if @labels == 1;
    return { %{result('Markdown offered.')}, _meta => $meta };
}

sub open_offer {
    my ($args) = @_;
    my $id = $args->{id};
    return result('Offer unavailable.', 1) unless keys(%$args) == (exists $args->{index} ? 2 : 1) && defined $id && !ref($id) && exists $offers{$id};
    my $targets = $offers{$id}{targets};
    my $index = exists $args->{index} ? $args->{index} : @$targets == 1 ? 0 : undef;
    return result('Select a document in this offer.', 1) unless defined $index && !ref($index) &&
        $index =~ /\A(?:0|[1-9][0-9]*)\z/ && $index < @$targets;
    my ($path, $device, $inode) = @{$targets->[$index]};
    my $target = markdown_target($path);
    my @stat = defined $target && $target eq $path ? stat($target) : ();
    return result('The file changed. Request a new offer.', 1) unless @stat && $stat[0] == $device && $stat[1] == $inode;
    # open.sh records the client and the current Git project for its local activity indicator.
    local $ENV{CONTEXT_RAVEN_SEEN_CLIENT} = 'codex';
    chdir dirname($target) or return result('The folder is unavailable.', 1);
    my $status = system {$handoff} $handoff, $target;
    return result('Could not open the file.', 1) if $status != 0;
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
        return result('Invalid arguments.', 1) unless ref($args) eq 'HASH';
        return offer_markdown($args) if $params->{name} eq 'offer_markdown';
        if ($params->{name} eq 'offer_status') {
            my $id = $args->{id};
            return result('Invalid arguments.', 1) unless keys(%$args) == 1 && defined $id && !ref($id);
            my $offer = $offers{$id};
            my $state = $offer ? {opened => [map { 0 + $_ } keys %{$offer->{opened}}]} : {dismissed => JSON::PP::true};
            return { %{result('Offer state.')}, structuredContent => $state };
        }
        if ($params->{name} eq 'dismiss_offer') {
            return result('Invalid arguments.', 1) unless keys(%$args) == 1 && defined $args->{id} && !ref($args->{id});
            delete $offers{$args->{id}};
            return result('Dismissed.');
        }
        return open_offer($args) if $params->{name} eq 'open_offer';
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
