# Load-generator CPU per 2 minutes of every phase (user/system/softirq/steal, % of all its vCPUs), to spot a noisy host.
# The rule itself works per measured minute (Ac11Measures.loadgen_steal; analyze_ac11_final.rb tables it).
#   cd SESSION_DIR && /usr/bin/ruby .../loadgen_steal.rb
require "json"; require "time"
at=->(d){JSON.parse(File.read("#{d}/relay_start.json"))["at"]}
Dir["pair*/*/{equal-load-*,hold-*,ramp*}"].sort_by{|d| [d[/pair\d/], at[d]]}.each do |d|
 t=File.readlines("#{d}/loadgen_proc_stat.tsv").drop(1).map{|l| l.split.map(&:to_f)}.select{|r| r.size==9}
 out=t.each_slice(120).map{|s| a,b=s.first,s.last; dl=b.zip(a).map{|x,y|x-y}; tot=dl[1..].sum; next if tot<=0; "#{(100*dl[1]/tot).round(1)}/#{(100*dl[3]/tot).round(1)}/#{(100*dl[7]/tot).round(1)}/#{(100*dl[8]/tot).round(1)}"}
 puts "#{at[d][11,8]} #{d} usr/sys/soft/steal per 2 min: #{out.compact.join("  ")}"
end
