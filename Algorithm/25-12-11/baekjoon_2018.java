import java.io.BufferedReader;
import java.io.InputStreamReader;
import java.io.IOException;

public class baekjoon_2018{
    public static void main(String args[]) throws IOException                                                                                                                                                                                                         {
        BufferedReader br = new BufferedReader(new InputStreamReader(System.in));

        int N = Integer.parseInt(br.readLine());
        int result = 1, start = 1, end = 1;
        
        long currentSum = 1;

        while (start <= end && start <= N/2){
            if(currentSum < N){
                end++;
                currentSum += end;
            }
            else if(currentSum > N){
                currentSum -= start;
                start++;
            }
            else{
                result++;
                currentSum -= start;
                start++;
            }
        }
        System.out.println(result);
    }
}