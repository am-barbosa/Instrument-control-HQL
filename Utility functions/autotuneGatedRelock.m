function result = autotuneGatedRelock(moku_pid, ringdown, varargin)
%AUTOTUNEGATEDRELOCK  Autotune the gated-ringdown acquisition proportional
%   gain by the fringe-lock behaviour AFTER the acquisition window.
%
%   result = autotuneGatedRelock(moku_pid, ringdown, ...) reproduces the
%   gated shutter cycle -- dark (freeze the integrator), then open with the
%   acquisition params, then hand back to the steady-state params after the
%   acquisition duration -- and, for each candidate acquisition proportional
%   gain, measures the error signal ONLY in a window that starts AFTER the
%   acquisition duration. Anything during the acquisition window is ignored
%   (those ring-down points are discarded anyway); what matters is whether
%   the lock is quiet once the soft-start has handed over to steady params.
%
%   It scores each gain by (i) the residual oscillation (AC content) and
%   (ii) the overall error level about the 0 V setpoint in that post-window,
%   and picks the HIGHEST acquisition gain that is still quiet on every
%   cycle. Rationale: with the long (~300 s) real dark period the mirror
%   drifts far, so a strong acquisition kick is wanted for fast capture; the
%   only thing that limits how high you can push the acquisition gain is a
%   handover kick that leaves the lock ringing past the acquisition window.
%   This finds that ceiling.
%
%   Because oscillation is a loop-stability property rather than a function
%   of the drift offset, a short 'dark_time_s' is enough to expose it -- you
%   do not have to wait the full operational dark period per candidate.
%   A LONGER dark drives a larger handover kick and therefore gives a more
%   conservative (lower, safer) ceiling; set 'dark_time_s' closer to
%   operation if you want the pessimistic answer, at the cost of test time.
%
%   The caller MUST disable MFLI ringdown triggering (ringdown.enable_acq =
%   false) before calling. On exit the shutter is left open with the
%   steady-state params applied and the control matrix engaged.
%
%   Name-value options:
%     'channel'                PID channel (default 1)
%     'ctrl_gain1'             control-matrix gain on open (default -1)
%     'ctrl_gain2'             control-matrix cross gain (default 0)
%     'int_crossover'          acq. integrator crossover (Hz), REQUIRED
%     'int_saturation'         acq. integrator saturation (dB), REQUIRED
%     'steady_prop_gain'       steady P restored at handover (dB), REQUIRED
%     'steady_int_crossover'   steady integrator crossover (Hz), REQUIRED
%     'steady_int_saturation'  steady integrator saturation (dB), REQUIRED
%     'acq_duration'           soft-start window to skip (s), REQUIRED
%     'gain_list'              acq. prop. gains to scan (dB), default -30:3:-6
%     'dark_time_s'            shutter-closed interval per cycle (default 10)
%     'guard_s'                skip just after handover (default 0.05 s)
%     'post_window_s'          post-acq measurement window (default 1 s)
%     'n_cycles'               cycles per gain (default 2)
%     'band_k'                 quiet if metric <= band_k * locked baseline
%                              (default 3)
%     'poll_timebase_s'        scope window per poll (default 5e-3 s)
%     'monitor_channel'        Moku monitor probe with the error (default 1)
%     'monitor_source'         monitor source (default 'Control1')
%     'trigger_source'         scope trigger source (default 'ProbeA')
%     'progress_fcn'           handle @(str) for status text (optional)
%     'abort_fcn'              handle returning true to abort (optional)
%
%   Returns a struct with fields:
%     success          logical
%     acq_prop_gain_dB chosen acquisition proportional gain (dB)
%     post_osc         post-window oscillation (AC RMS, V) at that gain
%     post_level       post-window error RMS about 0 V (V) at that gain
%     gains_dB         scanned gains (dB)
%     osc_by_gain      worst-cycle post-window AC RMS per gain (V)
%     level_by_gain    worst-cycle post-window RMS-about-0 per gain (V)
%     clean_by_gain    logical, quiet-and-locked per gain
%     message          human-readable summary

p = inputParser();
p.addRequired('moku_pid');
p.addRequired('ringdown');
p.addParameter('channel', 1);
p.addParameter('ctrl_gain1', -1);
p.addParameter('ctrl_gain2', 0);
p.addParameter('int_crossover', [], @(x) isnumeric(x) && isscalar(x));
p.addParameter('int_saturation', [], @(x) isnumeric(x) && isscalar(x));
p.addParameter('steady_prop_gain', [], @(x) isnumeric(x) && isscalar(x));
p.addParameter('steady_int_crossover', [], @(x) isnumeric(x) && isscalar(x));
p.addParameter('steady_int_saturation', [], @(x) isnumeric(x) && isscalar(x));
p.addParameter('acq_duration', [], @(x) isnumeric(x) && isscalar(x));
p.addParameter('gain_list', -30:3:-6);
p.addParameter('dark_time_s', 10);
p.addParameter('guard_s', 0.05);
p.addParameter('post_window_s', 1);
p.addParameter('n_cycles', 2);
p.addParameter('band_k', 3);
p.addParameter('poll_timebase_s', 5e-3);
p.addParameter('monitor_channel', 1);
p.addParameter('monitor_source', 'Control1');
p.addParameter('trigger_source', 'ProbeA');
p.addParameter('progress_fcn', []);
p.addParameter('abort_fcn', []);
p.parse(moku_pid, ringdown, varargin{:});
opt = p.Results;

assert(~isempty(opt.int_crossover) && ~isempty(opt.int_saturation), ...
    'autotuneGatedRelock: acq. int_crossover and int_saturation required.');
assert(~isempty(opt.steady_prop_gain) && ~isempty(opt.steady_int_crossover) ...
    && ~isempty(opt.steady_int_saturation), ...
    'autotuneGatedRelock: steady_prop_gain/int_crossover/int_saturation required.');
assert(~isempty(opt.acq_duration), 'autotuneGatedRelock: acq_duration required.');
assert(~isempty(ringdown) && isvalid(ringdown), ...
    'autotuneGatedRelock: a valid MyZiRingdown handle is required (shutter).');

ch      = opt.channel;
mon_ch  = opt.monitor_channel;
ch_fld  = sprintf('ch%d', mon_ch);
gains   = opt.gain_list(:).';

result = struct('success', false, 'acq_prop_gain_dB', NaN, ...
    'post_osc', NaN, 'post_level', NaN, 'gains_dB', gains, ...
    'osc_by_gain', nan(size(gains)), 'level_by_gain', nan(size(gains)), ...
    'clean_by_gain', false(size(gains)), 'message', '');

    function report(str)
        if ~isempty(opt.progress_fcn); opt.progress_fcn(str); end
    end
    function tf = aborted()
        tf = ~isempty(opt.abort_fcn) && opt.abort_fcn();
    end
    function openShutter(); ringdown.aux_out_on = true;  end
    function closeShutter(); ringdown.aux_out_on = false; end
    function ok = applyAcq(g)
        % False (not thrown) if the Moku cannot realize this acq gain at the
        % acq integrator crossover -- that candidate is simply skipped.
        try
            moku_pid.set_by_frequency(ch, 'prop_gain', g, ...
                'int_crossover', opt.int_crossover, ...
                'int_saturation', opt.int_saturation, 'strict', true);
            ok = true;
        catch
            ok = false;
        end
    end
    function applySteady()
        try
            moku_pid.set_by_frequency(ch, 'prop_gain', opt.steady_prop_gain, ...
                'int_crossover', opt.steady_int_crossover, ...
                'int_saturation', opt.steady_int_saturation);
        catch ME
            report(sprintf('Warning: could not apply steady params: %s', ME.message));
        end
    end

try
    moku_pid.set_monitor(mon_ch, opt.monitor_source);
    moku_pid.set_timebase(0, opt.poll_timebase_s);
    moku_pid.set_trigger('type', 'Edge', 'source', opt.trigger_source, ...
        'level', 0);

    % Steady locked baseline: the quiet reference for "no oscillation".
    openShutter();
    applySteady();
    moku_pid.set_control_matrix(ch, opt.ctrl_gain1, opt.ctrl_gain2);
    pauseAbort(0.5);
    [base_osc, base_lvl] = collectMetrics(0.5);
    osc_band = max(opt.band_k * base_osc, 1e-3);
    lock_band = max(opt.band_k * base_lvl, 2e-3);
    report(sprintf(['Locked baseline: osc %.3g V, level %.3g V => quiet if ', ...
        'post-acq osc <= %.3g V and level <= %.3g V.'], ...
        base_osc, base_lvl, osc_band, lock_band));

    osc_by_gain   = nan(size(gains));
    level_by_gain = nan(size(gains));

    for ig = 1:numel(gains)
        g = gains(ig);
        cyc_osc = nan(1, opt.n_cycles);
        cyc_lvl = nan(1, opt.n_cycles);

        for c = 1:opt.n_cycles
            if aborted()
                cleanupAndRestore();
                result.message = 'Aborted by user.';
                return
            end

            % --- dark: close shutter, freeze the integrator -------------
            closeShutter();
            moku_pid.set_control_matrix(ch, 0, 0);
            pauseAbort(opt.dark_time_s);

            % --- open with acquisition params ---------------------------
            openShutter();
            if ~applyAcq(g)
                cyc_osc(c) = Inf; cyc_lvl(c) = Inf;   % unrealizable => excluded
                report(sprintf(['Acq P = %+.1f dB rejected by the Moku ', ...
                    '(unrealizable at this crossover); skipped.'], g));
                break   % skip the remaining cycles for this gain
            end
            moku_pid.set_control_matrix(ch, opt.ctrl_gain1, opt.ctrl_gain2);

            % --- acquisition window (ignored) then hand to steady -------
            pauseAbort(opt.acq_duration);
            applySteady();
            pauseAbort(opt.guard_s);   % let the handover transient pass

            % --- measure ONLY the post-acquisition window ---------------
            [cyc_osc(c), cyc_lvl(c)] = collectMetrics(opt.post_window_s);
        end

        osc_by_gain(ig)   = max(cyc_osc);   % worst cycle
        level_by_gain(ig) = max(cyc_lvl);
        report(sprintf(['Acq P = %+.1f dB : post-acq osc %.3g V, level ', ...
            '%.3g V (worst of %d)'], g, osc_by_gain(ig), level_by_gain(ig), ...
            opt.n_cycles));
    end

    clean = (osc_by_gain <= osc_band) & (level_by_gain <= lock_band);
    result.gains_dB       = gains;
    result.osc_by_gain    = osc_by_gain;
    result.level_by_gain  = level_by_gain;
    result.clean_by_gain  = clean;

    if ~any(clean)
        cleanupAndRestore();
        result.message = ['No scanned gain gave a quiet lock after the ', ...
            'acquisition window. Every candidate either failed to capture ', ...
            'or rang past the handover. Widen the range or lengthen the ', ...
            'acquisition duration. Restored steady-state.'];
        return
    end

    % Highest acquisition gain that stays quiet on every cycle = the ceiling
    % set by post-acq ringing, which is what you want for fast capture.
    ibest = find(clean, 1, 'last');

    result.success          = true;
    result.acq_prop_gain_dB = gains(ibest);
    result.post_osc         = osc_by_gain(ibest);
    result.post_level       = level_by_gain(ibest);

    if ibest == numel(gains)
        edge_txt = [' It is the top of the swept range and still quiet -- ', ...
            're-run centred higher to find the ringing ceiling.'];
    else
        edge_txt = sprintf([' Gains above %+.1f dB rang past the handover; ', ...
            'this is the highest quiet one.'], gains(ibest));
    end
    result.message = sprintf(['Best acq. P = %+.1f dB: post-acq oscillation ', ...
        '%.3g V, error level %.3g V (baseline %.3g V / %.3g V).%s'], ...
        result.acq_prop_gain_dB, result.post_osc, result.post_level, ...
        base_osc, base_lvl, edge_txt);
    report(result.message);

    cleanupAndRestore();

catch ME
    try, cleanupAndRestore(); catch, end
    result.success = false;
    result.message = sprintf('Error during gated autotune: %s', ME.message);
end

    % ---- nested: AC RMS (oscillation) and RMS-about-0 (level) over a ----
    %      window of frames, in seconds ---------------------------------
    function [osc, lvl] = collectMetrics(window_s)
        acc = [];
        tw = tic;
        while toc(tw) < window_s
            if aborted(); break; end
            data = moku_pid.get_data();
            e = data.(ch_fld);
            e = e(isfinite(e));
            if ~isempty(e); acc = [acc, e(:).']; end %#ok<AGROW>
        end
        if isempty(acc)
            osc = 0; lvl = 0;
        else
            osc = std(acc - mean(acc));       % oscillation content
            lvl = sqrt(mean(acc.^2));          % distance from the 0 V setpoint
        end
    end

    % ---- nested: pause that stays responsive to the abort handle -------
    function pauseAbort(seconds)
        tw = tic;
        while toc(tw) < seconds
            if aborted(); return; end
            pause(min(0.25, seconds));
        end
    end

    % ---- nested: leave the lock in the normal steady state -------------
    function cleanupAndRestore()
        try, openShutter(); catch, end
        try, applySteady(); catch, end
        try, moku_pid.set_control_matrix(ch, opt.ctrl_gain1, opt.ctrl_gain2); catch, end
    end
end
