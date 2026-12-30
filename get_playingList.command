#!/bin/zsh
emulate -L zsh
umask 077
# Run the embedded importer with terminal input available for confirmations.
exec /usr/bin/perl -x "$0"
exit 1
: <<'END_PERL'
#!/usr/bin/perl
# Local playlist import. Playback is handled separately by src/shuffle.pl.
use strict;
use FindBin qw($RealBin);
use POSIX qw(strftime);
use File::Temp qw(tempfile);
use Fcntl qw(:flock);
use warnings;
use utf8;
use JSON::PP;
binmode STDOUT, ':encoding(UTF-8)';
binmode STDERR, ':encoding(UTF-8)';
$|=1;
umask 0077;
my $root=$RealBin;
my $data="$root/data";
my $songs="$data/songs.json";
use MIME::Base64 qw(decode_base64);
use Encode qw(encode decode);

use Errno qw(ENOENT EACCES EPERM);
my $app='com.netease.163music';
my $json=JSON::PP->new->canonical->utf8->allow_nonref->max_depth(120);
my $max=96*1024*1024;
sub fail {die "[$_[0]] $_[1]\n"}
sub clean {
    my $e=shift;
    return $1 if $e=~/^(\[[A-Z]\d\d\] [^\r\n]+)/;
    return "[E90] 读取器异常，行号 $1" if $e=~/ at [^\n]+ line (\d+)/;
    return '[E91] 读取器异常。';
}

sub lock_data {
    my ($dir)=@_;
    fail('F03','数据目录不可用。') if -l $dir || !-d $dir || -l "$dir/.lock";
    open my $lock,'>>:raw',"$dir/.lock" or fail('F03','无法建立本地锁。');
    flock($lock,LOCK_EX|LOCK_NB) or fail('B01','上一次操作仍在运行，请稍后重试。');
    return $lock;
}
sub write_file {
    my ($file,$bytes)=@_;
    my ($fh,$tmp)=tempfile('.write-XXXXXXXX',DIR=>$data,UNLINK=>0);
    binmode $fh;
    my $ok=print {$fh} $bytes;
    if (!$ok || !close($fh) || !rename($tmp,$file)){
        unlink $tmp;fail('F03','无法写入本地文件。');
    }
}
sub snapshot {return $json->encode({version=>3,ids=>$_[0]})."\n"}
sub changes {
    my ($old,$new)=@_;
    my %before=map {$_=>1} @$old;
    my %after=map {$_=>1} @$new;
    return (scalar(grep {!$before{$_}} @$new),scalar(grep {!$after{$_}} @$old));
}

# Exact paths only. No recursive search. Migrate from 2.3 on first install.
sub paths {
    my ($home,$root,$initial)=@_;
    my @sources;
    if($initial){
        push @sources,['旧版 2.3 的已确认清单',"$home/Library/Application Support/NetEaseLocalShuffle23/songs.json"];
    }
    push @sources,
        ['项目 imports 中的副本',"$root/imports/playingList"],
        ['网易云当前队列',"$home/Library/Containers/$app/Data/Documents/storage/file_storage/webdata/file/playingList"],
        ['下载目录中的副本',"$home/Downloads/playingList"];
    return @sources;
}
sub capture {
    my (@cmd)=@_;
    return unless -x $cmd[0];
    open my $fh,'-|',@cmd or return;
    binmode $fh;
    local $/; my $out=<$fh>;
    close $fh or return;
    return $out;
}
sub parse {
    my $raw=shift;
    $raw=~s/^\xef\xbb\xbf//;
    if($raw=~/^(?:\xff\xfe|\xfe\xff)/){$raw=encode('UTF-8',decode('UTF-16',$raw));}
    my $obj=eval{$json->decode($raw)};
    fail('F14','内容不是可识别的 JSON。') if $@;
    return $obj;
}
sub read_file {
    my $p=shift;
    open(my $fh,'<:raw',$p) or do {
        my $n=0+$!;
        fail('F11','没有找到文件。') if $n==ENOENT;
        fail('F12','系统拒绝读取。') if $n==EACCES || $n==EPERM;
        fail('F10',"打开文件失败，系统错误号 $n。");
    };
    fail('F15','文件超过 96 MiB。') if -s $fh > $max;
    local $/;my $raw=<$fh>;close($fh);
    fail('F13','文件为空。') unless defined($raw) && length($raw);
    if ($raw=~/\A[0-9,; \t\r\n]+\z/) {
        my @numbers=grep {length} split /[\s,;]+/,$raw;
        return \@numbers;
    }
    if($raw=~/^bplist|^\s*<(?:\?xml|plist)/){
        my $js=capture('/usr/bin/plutil','-convert','json','-o','-',$p);
        if(defined $js && $js=~/^\s*[\[\{"]/){
            my $obj=parse($js);
            return $obj unless ref($obj) eq 'HASH' && $obj->{'$archiver'};
            my $ar=$obj->{'$objects'};
            return parse(encode('UTF-8',$ar->[1])) if ref($ar) eq 'ARRAY' && @$ar==2 && !ref($ar->[1]);
        }
        my $xml=capture('/usr/bin/plutil','-convert','xml1','-o','-',$p);
        if(defined($xml) && $xml=~m{<plist[^>]*>\s*<data>([\s\w+/=]+)</data>\s*</plist>}){
            return parse(decode_base64($1));
        }
        fail('F16','属性列表结构未识别，未执行解档。');
    }
    return parse($raw);
}
sub unwrap {
    my $o=shift;
    for (1..3){last if ref($o) || !defined($o) || $o!~/^\s*[\[\{"]/; $o=parse(encode('UTF-8',$o));}
    return $o;
}
sub idok {defined($_[0]) && !ref($_[0]) && $_[0]=~/\A[1-9][0-9]{0,17}\z/}
sub ids {
    my ($a)=@_;
    fail('Q01','没有非空曲目列表。') unless ref($a) eq 'ARRAY' && @$a;
    fail('P07','本版本仅支持 1 至 801 首，未截断。') if @$a>801;
    my (@res,%seen);
    for my $t (@$a){
        my $id=$t;
        if(ref($t) eq 'HASH'){
            $id=$t->{id}//$t->{trackId}//$t->{songId};
            for(qw(song track)){ $id//=$t->{$_}{id} if ref($t->{$_}) eq 'HASH' }
        }
        fail('Q02','有无法识别的编号。') unless idok($id);
        fail('L02','有重复编号。') if $seen{$id}++;
        push @res,"$id";
    }
    return \@res;
}

# Accept ID arrays, track objects, plist/JSON snapshots and ID-only text.
# Only open the specific queue files listed above or a user-selected file.
sub read_list {
    my $path=shift;
    fail('F20','不接受文件夹、符号链接或特殊文件。') if !defined($path) || -l $path || (-e $path && !-f $path);
    my $data=read_file($path);
    for (1..8) {
        $data=unwrap($data);
        return ids($data) if ref($data) eq 'ARRAY';
        last unless ref($data) eq 'HASH';
        if(defined $data->{trackCount}) {
            my $a=$data->{trackIds}//$data->{tracks}//$data->{ids}//$data->{songs};
            fail('Q09','文件标注的曲目总数和清单长度不一致。') if ref($a) eq 'ARRAY' && (!idok($data->{trackCount}) || scalar(@$a) != $data->{trackCount});
        }
        my ($key)=grep{exists $data->{$_}}qw(trackIds tracks ids songs playingList queue playlist data list value result);
        last unless defined $key;
        $data=$data->{$key};
    }
    fail('Q01','未识别到歌曲编号，支持 playingList 副本、JSON 和每行一个编号的 TXT。');
}
sub note {
    my $msg=shift;
    write_file("$data/status.txt",encode('UTF-8',scalar(localtime)."\n$msg\n"));
}
# Read exactly one line. An empty line confirms the displayed selection.
sub ask {
    my $line='';
    while(1){
        my $n=sysread(STDIN,my $c,1);
        fail('X01','已取消。') unless $n;
        last if $c eq "\n";
        $line.=$c;
        fail('X01','输入过长，已取消。') if length $line>128;
    }
    $line=~s/^\s+|\s+$//g;
    return lc $line;
}
sub pick_file {
    print "playingList 通常位于 ~/Library/Containers/com.netease.163music/Data/Documents/storage/file_storage/webdata/file/\n";
    my $script='try
        return POSIX path of (choose file with prompt "选择 playingList 文件或副本")
    on error number -128
        return ""
    end try';
    open my $fh,'-|','/usr/bin/osascript','-e',encode('UTF-8',$script) or fail('A02','无法打开选择窗口。');
    local $/;
    my $path=<$fh>;
    my $closed=close $fh;
    fail('A02','无法打开选择窗口。') unless $closed;
    $path=~s/\n\z// if defined $path;
    fail('X01','已取消，未改动清单。') unless defined($path) && length($path);
    return $path;
}
# Keep filesystem bytes intact for file access. Decode only for the terminal.
sub display_path {
    my ($path)=@_;
    $path=decode('UTF-8',$path) unless utf8::is_utf8($path);
    $path=~s/([\x00-\x1f\x7f])/sprintf("\\x%02X",ord($1))/ge;
    return $path;
}
sub preview {
    my ($name,$file,$a,$manual)=@_;
    my $when=strftime('%Y-%m-%d %H:%M',localtime((stat $file)[9]//time));
    my $n=scalar @$a;
    print "已找到可用清单，读到 $n 首，编号无重复。\n";
    print "来源  $name   ·   $when\n";
    print "文件路径  ",display_path($file),"\n";
    if(-f $songs){
        my $prev=eval{read_list($songs)};
        if(!$prev){
            print "已有清单无法解析。保存会覆盖它，输入 q 可先退出备份。\n";
            $prev=[];
        }
        my ($add,$remove)=changes($prev,$a);
        print '原有 '.scalar(@$prev)." 首，新增 $add 首，移出 $remove 首。\n";
    }
    print "请对照歌单数量与来源。当前队列也可能来自其他歌单。\n";
    print $manual ? "回车保存，m 重新选择，q 取消  > " : "回车保存，n 查看下一来源，m 手动选择，q 取消  > ";
    my $answer=ask();
    return 'manual' if $answer eq 'm';
    return 'next' if !$manual && $answer eq 'n';
    fail('X01','已取消，现有清单不变。') unless $answer eq '' || $answer eq "$n";
    write_file($songs,snapshot($a));
    note("已导入 $n 首。尚未发送播放请求。");
    print "\n已保存 $n 首到 data/songs.json。\n";
    print "本次导入的源文件路径\n",display_path($file),"\n";
    return 'saved';
}
sub sync_songs {
    print "1  自动搜索并导入 playingList\n2  手动选择 playingList 文件\n";
    print "请选择，回车默认 1，q 取消  > ";
    my $mode=ask();
    fail('X01','已取消。') unless $mode=~/\A[12]?\z/;
    if ($mode ne '2'){
        my $initial=!-e $songs;
        my @sources=paths($ENV{HOME},$root,$initial);
        my $total=scalar @sources;
        print "\n开始自动搜索，共 $total 个位置。\n";
        print "本项目已有 data/songs.json，跳过旧版 2.3 清单。\n" unless $initial;
        my ($index,$found,$manual)=(0,0,0);
        for my $src (@sources){
            my ($label,$p)=@$src;
            ++$index;
            print "\n[$index/$total] 正在检查 $label\n",display_path($p),"\n";
            my $a=eval {read_list($p)};
            if($@){
                my $err=clean($@);
                print $err=~/^\[F11\]/ ? "未找到文件。\n" : "跳过  $err\n";
                next;
            }
            ++$found;
            my $ret=preview($label,$p,$a);
            return if $ret eq 'saved';
            if($ret eq 'manual'){ $manual=1; last }
            print "\n已跳过此文件。\n";
        }
        unless($manual){
            print $found ? "已检查全部位置，没有选用清单。\n" : "已检查全部位置，未找到可用清单。\n";
        }
        print "\n转入手动选择。若遇 F12，请选取可读的副本。\n";
    }
    while(1){
        my $file=pick_file();
        print "\n正在检查手动选择的文件\n",display_path($file),"\n";
        my $a=read_list($file);
        return if preview('手动选择的文件',$file,$a,1) eq 'saved';
    }
}
sub main {
    fail('F03','不能使用符号链接作为 data 目录。') if -l $data;
    if(!-d $data){mkdir($data,0700) or fail('F03','无法创建 data 目录。')}
    my $lock=lock_data($data);
    sync_songs();
}
eval {main();1} or do {
    my $msg=clean($@);
    print STDERR "$msg\n";
    exit($msg=~/^\[X01\]/ ? 0 : 1);
};
__END__
END_PERL
