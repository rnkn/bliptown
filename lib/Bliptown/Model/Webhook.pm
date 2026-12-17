package Bliptown::Model::Webhook;
use Mojo::Base -base;
use Mojo::Util qw(secure_compare);
use Digest::SHA qw(hmac_sha256_hex);

sub verify_signature {
	my ($self, $args) = @_;
	my $req = $args->{request};
	my $sig = $args->{signature};

	my @parts = split /;/, $sig;

	my ($ts_key, $timestamp) = split /=/, $parts[0], 2;
	return unless $ts_key eq 'ts';
	return unless $timestamp;

	my ($h1_key, $hash) = split /=/, $parts[1], 2;
	return unless $h1_key eq 'h1';
	return unless $hash;

	my $payload = $timestamp . ':' . $req;
	my $hmac = hmac_sha256_hex($payload, $ENV{BLIPTOWN_PADDLE_WEBHOOK_KEY});
	return 1 if secure_compare $hmac, $hash;
}

return 1;
